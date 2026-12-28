{
  description = "shikumi is a Haskell-native framework for typed, structured, evaluable, reproducible, and optimizable language-model programs built over baikai.";

  # Every module-owned input is decided by the module's pins: the haskell-nix-dev,
  # haskell-nix, redpanda-container, nix2container, and okf revisions below. Everything else `follows` them,
  # so this project's flake.lock is a pure function of those revs — every project on
  # this nix-haskell-flake version locks to byte-identical pins and shares one store closure
  # instead of each re-resolving `master` on its own schedule.
  #
  # The rev lives in the URL, not only in flake.lock, which is what makes it stick: a
  # rev-pinned input cannot be moved by `nix flake update`, so a stray full update in this
  # project is a no-op here and only touches inputs you added yourself. Verify with
  # `git diff flake.lock` — it should come back empty.
  #
  # seihou-managed: to move the toolchain, shared patches, or image builder, release a new
  # nix-haskell-flake version and `seihou update nix-haskell-flake`. Editing a rev here is a
  # conflict at the next run.
  inputs = {
    haskell-nix-dev.url = "github:shinzui/haskell-nix-dev/21933607e80ec4660a28a125a6f4c0707e358caf";
    nixpkgs.follows = "haskell-nix-dev/nixpkgs";
    flake-parts.follows = "haskell-nix-dev/flake-parts";
    treefmt-nix.follows = "haskell-nix-dev/treefmt-nix";
    pre-commit-hooks.follows = "haskell-nix-dev/pre-commit-hooks";

    # nix2container v1.1.0; available to unmanaged service image definitions.
    # Always locked, with the same nixpkgs as the application and toolchain.
    nix2container = {
      url = "github:nlewo/nix2container/e503eb81630a0c5d7ec244e08e0733650235d8f1";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Shared Haskell patch registry (mori://shinzui/haskell-nix), available to
    # ./flake.module.nix when project-specific package wiring needs it. Keeping every
    # module-owned input present makes the shipped lock exact for every feature combination;
    # unused inputs are locked but never built. Both follows keep the graph to one
    # haskell-nix-dev and nixpkgs.
    haskell-nix = {
      url = "github:shinzui/haskell-nix/61204acee837ca1237aef048367e12feb53c4009";
      inputs.haskell-nix-dev.follows = "haskell-nix-dev";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Project-local Redpanda on Apple Container (macOS), consumed by
    # ./nix/redpanda.nix only when nix.redpanda is enabled. Its scripts.nix and
    # defaults.nix are imported as files, so Apple-Silicon-only outputs are never
    # evaluated on Linux. Rev-pinned by the module; nixpkgs follows to keep one nixpkgs.
    redpanda-container = {
      url = "github:shinzui/redpanda-container/2107c2856a19e586a8c65d0280bb54f221678b6f";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    # Released okf CLI (mori://shinzui/okf/packages/okf-cli 0.13.0.0) for validating
    # and editing OKF documentation bundles; added to the dev shell only when nix.okf
    # is enabled. Its toolchain, image and Redpanda inputs follow this flake's, so the
    # CLI builds on the shared GHC/nixpkgs. Its haskell-nix stays its own node because
    # okf carries a project-specific patch-registry override.
    okf = {
      url = "github:shinzui/okf/e0dd9e3047285caff6c4c4d9c6aee06e6ebb31b7";
      inputs.haskell-nix-dev.follows = "haskell-nix-dev";
      inputs.nix2container.follows = "nix2container";
      inputs.redpanda-container.follows = "redpanda-container";
    };
  };

  # The haskell-nix-dev base flake's binary cache, so the first `nix develop` downloads
  # prebuilt GHC/HLS/cabal instead of compiling HLS from source. nixConfig is only honored
  # for users who trust this flake; for a guaranteed pull run `cachix use shinzui` once, or
  # add these two lines to your nix.conf.
  nixConfig = {
    extra-substituters = [ "https://shinzui.cachix.org" ];
    extra-trusted-public-keys = [ "shinzui.cachix.org-1:QEmAoJrA9WwLP0uxfDgktLi2BRrcvQQWdz8NzcMg4/E=" ];
  };

  # This flake is a thin, seihou-managed shell. All project wiring lives in the
  # imported modules under ./nix, and your own customizations belong in an
  # (optional, unmanaged) ./flake.module.nix — see flake.module.nix.example.
  outputs = inputs@{ flake-parts, nixpkgs, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      systems = nixpkgs.lib.systems.flakeExposed;

      imports =
        [
          ./nix/haskell.nix
          ./nix/treefmt.nix
          ./nix/pre-commit.nix
        ]
        # Your project-specific customizations. seihou never generates, touches,
        # or migrates this file, so it is the conflict-free place to extend.
        ++ nixpkgs.lib.optional (builtins.pathExists ./flake.module.nix) ./flake.module.nix;
    };
}
