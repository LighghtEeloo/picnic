{
  description = "Picnic — companion reader for printed Japanese manga";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixpkgs-unstable";

  outputs = { self, nixpkgs }:
    let
      systems = [ "aarch64-darwin" "x86_64-darwin" ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
      version = "0.0.10";
    in
    {
      packages = forAllSystems (system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = self.packages.${system}.picnic;

          picnic = pkgs.stdenvNoCC.mkDerivation {
            pname = "picnic";
            inherit version;

            src = pkgs.fetchurl {
              url = "https://github.com/LighghtEeloo/picnic/releases/download/v${version}/Picnic-${version}.zip";
              hash = "sha256-p1z0VMPQp23qIAqm3YeXGv2lfxXuSXQ6NDqtzLZk6n0=";
            };

            nativeBuildInputs = [ pkgs.unzip ];

            dontUnpack = true;
            dontConfigure = true;
            dontBuild = true;
            # Preserve the Developer ID signature, entitlements, and stapled notarization ticket.
            dontFixup = true;

            installPhase = ''
              runHook preInstall
              mkdir -p "$out/Applications" "$out/bin"
              unzip -q "$src" -d "$out/Applications"
              # ditto release archives include AppleDouble (._*) sidecars that invalidate codesign if kept.
              find "$out/Applications/Picnic.app" -name '._*' -delete
              rm -rf "$out/Applications/__MACOSX"
              cat > "$out/bin/picnic" <<EOF
              #!/bin/sh
              exec /usr/bin/open -a "$out/Applications/Picnic.app" "\$@"
              EOF
              chmod +x "$out/bin/picnic"
              runHook postInstall
            '';

            meta = with pkgs.lib; {
              description = "Companion reader for printed Japanese manga";
              homepage = "https://github.com/LighghtEeloo/picnic";
              license = with licenses; [ mit asl20 ];
              platforms = platforms.darwin;
              sourceProvenance = [ sourceTypes.binaryNativeCode ];
              mainProgram = "picnic";
            };
          };
        });

      apps = forAllSystems (system: {
        default = {
          type = "app";
          program = "${self.packages.${system}.picnic}/bin/picnic";
        };
      });
    };
}
