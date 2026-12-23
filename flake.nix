{
  description = "Elixir NCM Classifier Nix Environment";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
  };

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
    in
    {
      devShells.${system}.default = pkgs.mkShell {
        #Definition of all dependencies available on shell
        buildInputs = with pkgs; [
          # Elixir hot reload tools
          inotify-tools

          # Stack BEAM (Elixir)
          beam28Packages.erlang
          beam28Packages.elixir_1_20
          beam28Packages.expert

          # Inspection and CLI tools
          postgresql_17
          docker
          unzip
          libxml2
          poppler-utils
          jq
          curl
        ];

        shellHook = ''
          export MIX_HOME=$PWD/.nix-mix
          export HEX_HOME=$PWD/.nix-hex
          export PATH=$MIX_HOME/bin:$HEX_HOME/bin:$PATH

          echo "🟢 Development environment loaded."
        '';
      };
    };
}
