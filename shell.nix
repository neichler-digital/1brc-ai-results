# Backwards compatibility wrapper for nix-shell users
# Prefer using: nix develop
(builtins.getFlake (toString ./.)).devShells.${builtins.currentSystem}.default
