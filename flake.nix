{
  description = "Clojure-like language compiled for a register VM";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "aarch64-darwin"
        "x86_64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAll = f: nixpkgs.lib.genAttrs systems (s: f nixpkgs.legacyPackages.${s});
    in
    {
      devShells = forAll (pkgs: {
        default = pkgs.mkShell {
          packages = [
            pkgs.zig
            pkgs.zls
            pkgs.just
            # Runs prysk for the command-line tests (pyproject.toml).
            pkgs.uv
            # Formatters for treefmt.toml
            pkgs.treefmt
            pkgs.nixfmt
            pkgs.shfmt
            pkgs.prettier
            pkgs.zprint
          ];
        };
      });
    };
}
