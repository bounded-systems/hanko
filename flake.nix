{
  description = "hanko: list and answer chitin's --as bobby intents on the Mac, signed with chitin-se (Touch ID)";

  # Built the way chitin builds chitin-se: nixpkgs swiftc, system frameworks only, no SwiftPM.
  # home takes this flake as an input and installs packages.<system>.default (its flake.lock is the pin);
  # home's own CI builds it. No updater, no codesign: the linker's ad-hoc signature is what runs.
  # 26.05-darwin: unstable (26.11) dropped x86_64-darwin, and orthrus (x86_64) is where this was first built.
  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-26.05-darwin";

  outputs = { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "x86_64-darwin" ];
      forAll = f: nixpkgs.lib.genAttrs systems (system: f nixpkgs.legacyPackages.${system});
      version = "0.1.0";
    in {
      packages = forAll (pkgs: rec {
        hanko = pkgs.stdenv.mkDerivation {
          pname = "hanko";
          inherit version;
          src = pkgs.lib.fileset.toSource {
            root = ./.;
            fileset = pkgs.lib.fileset.unions [ ./Sources ./Info.plist ];
          };
          nativeBuildInputs = [ pkgs.swift ];
          # One module: HankoKit's sources and the app together (HankoApp.swift imports HankoKit only under SwiftPM).
          buildPhase = ''
            runHook preBuild
            swiftc -O -parse-as-library -module-name Hanko Sources/HankoKit/*.swift Sources/Hanko/*.swift -o Hanko
            runHook postBuild
          '';
          installPhase = ''
            runHook preInstall
            app=$out/Applications/Hanko.app/Contents
            install -Dm755 Hanko $app/MacOS/Hanko
            mkdir -p $app && substitute Info.plist $app/Info.plist --replace-fail @VERSION@ ${version}
            runHook postInstall
          '';
          meta.platforms = pkgs.lib.platforms.darwin;
        };
        default = hanko;
      });
    };
}
