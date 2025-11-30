{
  description = "1brc-ai-results development environment";

  inputs = {
    # Pinned to specific revision to reuse existing cached packages
    nixpkgs.url = "github:NixOS/nixpkgs/4dc2fc4e62dbf62b84132fe526356fbac7b03541";
  };

  outputs = { self, nixpkgs }:
    let
      # Support multiple systems
      supportedSystems = [ "x86_64-linux" "aarch64-linux" "x86_64-darwin" "aarch64-darwin" ];
      forAllSystems = nixpkgs.lib.genAttrs supportedSystems;

      nixpkgsFor = forAllSystems (system: import nixpkgs { inherit system; });
    in
    {
      devShells = forAllSystems (system:
        let
          pkgs = nixpkgsFor.${system};
        in
        {
          default = pkgs.mkShell {
            buildInputs = with pkgs; [
              # Build dependencies
              zig
              nim
              red
              ocaml
              rustc
              zulu21
              clojure
              makeWrapper

              # Shell dependencies
              terraform-providers.aws
              gnumake
              curl
            ];

            shellHook = ''
              echo "Development environment loaded"
            '';
          };
        });
    };
}
