{
  description = "Terminal Markdown editor for Linux";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      packages.${system}.default = pkgs.stdenv.mkDerivation {
        pname = "polynucleotide";
        version = "0-unstable-${self.shortRev or "dirty"}";
        src = self;

        nativeBuildInputs = [
          pkgs.odin
          pkgs.removeReferencesTo
        ];

        buildPhase = ''
          runHook preBuild
          odin build . -o:speed -out:polynucleotide
          runHook postBuild
        '';

        # Source locations in the binary name the compiler's directory, which
        # would make every install depend on the whole compiler.
        installPhase = ''
          runHook preInstall
          install -Dm755 polynucleotide -t $out/bin
          remove-references-to -t ${pkgs.odin} $out/bin/polynucleotide
          ln -s polynucleotide $out/bin/pncl
          runHook postInstall
        '';
        disallowedReferences = [ pkgs.odin ];

        meta = {
          description = "Terminal Markdown editor for Linux";
          homepage = "https://github.com/MultiCoders/polynucleotide";
          mainProgram = "polynucleotide";
          platforms = [ system ];
        };
      };
    };
}
