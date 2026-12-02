{-# LANGUAGE DataKinds #-}

-- | The reflection proposer for side questions: a program that reads the
-- examples a decision program gets wrong and writes yes\/no questions whose
-- answers would reveal the right answer, plus the cleaning of what it writes and
-- the rendering of its inputs.
--
-- The method follows the MIT-licensed DSPy package @dspy-side-questions@
-- (@mori:\/\/cmpnd-ai\/dspy-side-questions@); the prompt is written for this
-- repository.
--
-- Proposed questions are untrusted input: 'cleanQuestions' rewrites names to the
-- side-question grammar, bounds the text, removes blanks and duplicates, avoids
-- reserved names and caps the list before any question can enter a request.
module Shikumi.Optimize.SideQuestions.Propose
  ( ProposeIn (..),
    ProposeOut (..),
    ProposedQuestion (..),
    sideQuestionProposer,
    cleanQuestions,
    renderTask,
    renderQuestion,
    renderQuestionsSoFar,
    renderExamples,
    prettyJSON,
  )
where

import Data.Aeson (Value (..), object, toJSON, (.=))
import Data.Aeson.Key qualified as Key
import Data.Aeson.KeyMap qualified as KM
import Data.Aeson.Text (encodeToLazyText)
import Data.Char (isAsciiLower, isDigit)
import Data.List (sortOn)
import Data.Maybe (fromMaybe)
import Data.Text (Text)
import Data.Text qualified as T
import Data.Text.Lazy qualified as TL
import Data.Vector qualified as V
import GHC.Generics (Generic)
import Shikumi.Adapter (ToPrompt)
import Shikumi.Decision (Judgment (..), JudgmentKind (..))
import Shikumi.Decision.Side (SideQuestion (..))
import Shikumi.Module (predict)
import Shikumi.Optimize.SideQuestions.Engine (ExampleRow (..), FieldRow (..))
import Shikumi.Program (Program)
import Shikumi.Schema (Field, FromModel, ToSchema, Validatable, unField)
import Shikumi.Signature (mkSignature)

-- | One reflection call's input.
data ProposeIn = ProposeIn
  { task :: Field "The task description and the item fields the reader sees." Text,
    question :: Field "Their question, its answer type, and its answer options." Text,
    questionsSoFar :: Field "Your questions asked so far, each with a weight showing how strongly its answers moved the final answer. A weight near zero means no effect." Text,
    examples :: Field "Items, worst first, as JSON." Text,
    maxQuestions :: Int
  }
  deriving stock (Generic, Show)

instance FromModel ProposeIn

instance ToPrompt ProposeIn

-- | One proposed question, as the reflection model writes it.
data ProposedQuestion = ProposedQuestion
  { name :: Field "Short snake_case identifier." Text,
    question :: Field "The yes/no question, asked about the item." Text,
    yesMeans :: Field "Optional: what a yes answer means, if not obvious." Text,
    noMeans :: Field "Optional: what a no answer means, if not obvious." Text,
    targets :: Field "Which factor this question covers." Text
  }
  deriving stock (Generic, Show, Eq)

instance ToSchema ProposedQuestion

instance FromModel ProposedQuestion

-- | One reflection call's output.
data ProposeOut = ProposeOut
  { factors :: Field "The factors that decide the answer, one per line, written before reading the examples." Text,
    mistakes :: Field "The factors and kinds of item the reader gets wrong, one per line." Text,
    questions :: [ProposedQuestion]
  }
  deriving stock (Generic, Show, Eq)

instance ToSchema ProposeOut

instance FromModel ProposeOut

instance ToPrompt ProposeOut

instance Validatable ProposeOut

-- | The default reflection program: one predict node.
sideQuestionProposer :: Program ProposeIn ProposeOut
sideQuestionProposer = predict (mkSignature proposerInstruction)

proposerInstruction :: Text
proposerInstruction =
  T.unlines
    [ "Someone needs one question answered for each of many items. A reader is shown the task description and one item, reads it once, and answers yes/no questions about it. The reader has good common sense but cannot look anything up, take notes or work step by step, and often gets the main question wrong. The main question cannot be changed, but you can add more yes/no questions. Each added question is answered separately, without sight of the others, and the answers are combined afterwards into the final answer.",
      "",
      "Your goal is to write the questions whose answers reveal the most about the right answer to the main question. Think of a game of twenty questions in which every question must be written before any is answered: the list as a whole must cover the space of items.",
      "",
      "Aim for questions that:",
      "- apply to nearly every item, with a sizeable share of yes answers;",
      "- split the items along a dimension that matters for the main question: an element of a rule in the task, the topic, the parties involved, the setting, the kind of document;",
      "- each reveal something that the main question and the other questions do not. Never merely reword the main question.",
      "",
      "Work in this order:",
      "1. Write `factors`: the factors that decide the right answer, from the task alone, before you read the examples.",
      "2. Read the examples, worst scored first. Compare the badly scored items with the well scored ones and write `mistakes`: the factors and kinds of item the reader gets wrong.",
      "3. Write the list of questions, giving more questions to the factors behind the mistakes.",
      "4. Review your questions asked so far by their weights. Replace those with a weight near zero. Keep those with large weights unless the examples show that they mislead.",
      "",
      "How to write each question:",
      "- One judgment per question. Split anything joined by \"and\". A short list of alternatives is fine when they are examples of one idea.",
      "- Phrase it so that yes means the property is present. Do not use negations.",
      "- Ask about the item directly, and name the item's field in backticks.",
      "- Make the boundary between yes and no clear. Ask whether something holds, not how much of it there is.",
      "- Fill in `yesMeans` and `noMeans` only when the boundary is subtle; otherwise leave them empty.",
      "- No counting, arithmetic, numeric comparison or ordering of dates.",
      "- Do not quote or closely paraphrase any one item.",
      "- Give each question a short snake_case `name` and say in `targets` which factor it covers.",
      "",
      "Return at most `maxQuestions` questions. If the current list cannot be improved, return it unchanged."
    ]

-- ---------------------------------------------------------------------------
-- Cleaning
-- ---------------------------------------------------------------------------

-- | Turn proposals into side questions that always pass
-- 'Shikumi.Decision.Side.validateSideQuestions' against the reserved output
-- field names. In order: skip a blank question; bound the question to 500
-- characters and each meaning to 300; derive the name from the proposed name,
-- or from the question when the name is blank, by lower-casing, replacing each
-- run of other characters with one underscore, trimming underscores, using @q@
-- when nothing is left, prefixing @q_@ when it does not start with a letter, and
-- truncating to 40 characters; skip a question whose text and meanings repeat an
-- earlier one; suffix @_2@, @_3@, ... to a reserved or taken name; stop at the cap.
cleanQuestions :: Int -> [Text] -> [ProposedQuestion] -> [SideQuestion]
cleanQuestions cap reserved = go []
  where
    go kept [] = reverse kept
    go kept (ProposedQuestion rawName rawQuestion rawYes rawNo _ : rest)
      | length kept >= cap = reverse kept
      | T.null text = go kept rest
      | any sameText kept = go kept rest
      | otherwise = go (SideQuestion freeName text yes no : kept) rest
      where
        text = T.take 500 (T.strip (unField rawQuestion))
        yes = meaning (unField rawYes)
        no = meaning (unField rawNo)
        proposed = T.strip (unField rawName)
        base = sanitize (if T.null proposed then T.take 40 text else proposed)
        used = reserved ++ [n | SideQuestion n _ _ _ <- kept]
        freeName
          | base `notElem` used = base
          | otherwise = case [c | k <- [2 :: Int ..], let suffix = "_" <> T.pack (show k), let c = T.take (40 - T.length suffix) base <> suffix, c `notElem` used] of
              c : _ -> c
              [] -> base
        sameText (SideQuestion _ t y n) = t == text && y == yes && n == no
    meaning t = let s = T.take 300 (T.strip t) in if T.null s then Nothing else Just s

sanitize :: Text -> Text
sanitize raw =
  let lowered = T.toLower raw
      allowed c = isAsciiLower c || isDigit c || c == '_'
      collapsed = T.concat [if T.all allowed g then g else "_" | g <- T.groupBy (\a b -> allowed a == allowed b) lowered]
      squeezed = T.intercalate "_" (filter (not . T.null) (T.splitOn "_" collapsed))
      nonEmpty = if T.null squeezed then "q" else squeezed
      lettered = case T.uncons nonEmpty of
        Just (c, _) | isAsciiLower c -> nonEmpty
        _ -> "q_" <> nonEmpty
   in T.take 40 lettered

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

-- | The task description and input fields from the engine's task state.
renderTask :: Value -> Text
renderTask state = "Task description: " <> textAt "instructions" <> "\n\nInput fields:\n" <> textAt "input_fields"
  where
    textAt k = case state of
      Object o | Just (String t) <- KM.lookup (Key.fromText k) o -> t
      _ -> ""

-- | The decision output (or outputs) the questions should help with.
renderQuestion :: [Judgment] -> Text
renderQuestion = \case
  [j] -> prettyJSON (describeJudgment j)
  js ->
    prettyJSON $
      object
        [ "question" .= ("Several questions are asked about each item; your new questions serve all of them." :: Text),
          "answer_options" .= Object (KM.fromList [(Key.fromText (judgmentField j), describeJudgment j) | j <- js])
        ]

describeJudgment :: Judgment -> Value
describeJudgment (Judgment f instruction kind) =
  object
    [ "question" .= fromMaybe f instruction,
      "answer_type" .= answerType,
      "answer_options" .= options
    ]
  where
    (answerType, options) = case kind of
      JudgeBoolean t n -> ("yes/no" :: Text, object ["yes" .= t, "no" .= n])
      JudgeChoice labels -> ("pick one option", Object (KM.fromList [(Key.fromText l, fromMaybe Null d) | (l, d) <- labels]))
      JudgeOrdered levels -> ("position on an ordered scale, lowest first", toJSON levels)

-- | The current list with each question's weight, or @None yet.@
renderQuestionsSoFar :: [SideQuestion] -> [Double] -> Text
renderQuestionsSoFar [] _ = "None yet."
renderQuestionsSoFar qs ws =
  prettyJSON . toJSON $
    [ object
        ( ["name" .= n, "question" .= i, "weight" .= roundTo 3 w]
            ++ ["yes_means" .= y | Just y <- [t]]
            ++ ["no_means" .= no | Just no <- [f]]
        )
    | (SideQuestion n i t f, w) <- zip qs (ws ++ repeat 0)
    ]

-- | Example rows, worst score first. String values inside @item@ are cut to
-- 4,000 characters.
renderExamples :: [ExampleRow] -> Text
renderExamples rows = prettyJSON (toJSON (map render (sortOn (\(ExampleRow _ _ _ s) -> s) rows)))
  where
    render (ExampleRow item fields answers s) = case fields of
      [FieldRow _ correct reader final] ->
        object
          [ "item" .= truncateStrings item,
            "correct_answer" .= correct,
            "reader_answer" .= reader,
            "answers_to_your_questions" .= answerObject answers,
            "final_answer" .= final,
            "score" .= roundTo 3 s
          ]
      _ ->
        object
          [ "item" .= truncateStrings item,
            "their_questions"
              .= Object
                ( KM.fromList
                    [ (Key.fromText f, object ["correct_answer" .= correct, "reader_answer" .= reader, "final_answer" .= final])
                    | FieldRow f correct reader final <- fields
                    ]
                ),
            "answers_to_your_questions" .= answerObject answers,
            "score" .= roundTo 3 s
          ]
    answerObject answers = Object (KM.fromList [(Key.fromText n, toJSON (roundTo 3 p)) | (n, p) <- answers])

truncateStrings :: Value -> Value
truncateStrings = \case
  String t -> String (T.take 4000 t)
  Object o -> Object (KM.map truncateStrings o)
  Array a -> Array (V.map truncateStrings a)
  other -> other

roundTo :: Int -> Double -> Double
roundTo digits x = fromIntegral (round (x * 10 ^ digits) :: Integer) / 10 ^ digits

-- | JSON with two-space indentation, keys in the order 'KM.toList' gives.
prettyJSON :: Value -> Text
prettyJSON = go 0
  where
    go :: Int -> Value -> Text
    go depth = \case
      Object o
        | KM.null o -> "{}"
        | otherwise ->
            "{\n"
              <> T.intercalate ",\n" [pad (depth + 1) <> scalar (String (Key.toText k)) <> ": " <> go (depth + 1) v | (k, v) <- KM.toList o]
              <> "\n"
              <> pad depth
              <> "}"
      Array a
        | V.null a -> "[]"
        | otherwise -> "[\n" <> T.intercalate ",\n" [pad (depth + 1) <> go (depth + 1) v | v <- V.toList a] <> "\n" <> pad depth <> "]"
      v -> scalar v
    pad n = T.replicate (2 * n) " "
    scalar = TL.toStrict . encodeToLazyText
