{
  description = "Runkeeper の GPX を Grafana 向け JSON に変換するツール";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.05";
    flake-utils.url = "github:numtide/flake-utils";
    treefmt-nix.url = "github:numtide/treefmt-nix";
  };

  outputs =
    {
      self,
      nixpkgs,
      flake-utils,
      treefmt-nix,
    }:
    flake-utils.lib.eachDefaultSystem (
      system:
      let
        pkgs = import nixpkgs { inherit system; };
        hpkgs = pkgs.haskell.packages.ghc9122;
        treefmtEval = treefmt-nix.lib.evalModule pkgs ./treefmt.nix;
      in
      {
        formatter = treefmtEval.config.build.wrapper;

        devShells.default = pkgs.mkShell {
          packages = [
            treefmtEval.config.build.wrapper
            # ライブラリを追加する場合は ghcWithPackages の引数リストに足す。
            (hpkgs.ghcWithPackages (ps: [
              ps.aeson
              ps.hspec
              ps.optparse-applicative
              # xml-conduit は nixpkgs 側で doctest スイートが落ちるため検査を外す。
              (pkgs.haskell.lib.dontCheck ps.xml-conduit)
            ]))
            hpkgs.haskell-language-server
            # Grafana スタックの起動に使う。
            pkgs.podman
          ];
        };
      }
    );
}
