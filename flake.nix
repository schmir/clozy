{
  description = "Clojure-like language compiled for a register VM";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs =
    { self, nixpkgs }:
    let
      systems = [
        "aarch64-darwin"
        "aarch64-linux"
        "x86_64-linux"
      ];
      forAll = f: nixpkgs.lib.genAttrs systems (s: f nixpkgs.legacyPackages.${s});
    in
    {
      devShells = forAll (
        pkgs:
        let
          # What treefmt runs, for the format check in CI. zig is here for
          # `zig fmt`. git makes treefmt skip the ignored files.
          fmt = pkgs.mkShell {
            packages = [
              pkgs.gitMinimal
              pkgs.just
              pkgs.nixfmt
              pkgs.prettier
              pkgs.shfmt
              pkgs.treefmt
              # Runs ruff and prysk (pyproject.toml).
              pkgs.uv
              pkgs.zig
              pkgs.zprint
            ];
          };
          # What the tests need. prysk and pytest come from uv.lock.
          test = pkgs.mkShell {
            packages = [
              pkgs.just
              pkgs.uv
              pkgs.zig
            ];
          };
          # What `just archive` needs, for the release job in CI. git gives
          # the version of a -dev build.
          ci = pkgs.mkShell {
            packages = [
              pkgs.gitMinimal
              pkgs.gnutar
              pkgs.just
              pkgs.xz
              pkgs.zig
            ];
          };
        in
        {
          inherit ci fmt test;

          default = pkgs.mkShell {
            inputsFrom = [
              ci
              fmt
              test
            ];
            packages = [
              pkgs.zls
              # rsvg-convert makes a PDF of the SVG of examples/wifi-qr.clj.
              pkgs.librsvg
            ];
          };
        }
      );
    };
}
