{
  description = "scanner: Android photo->3D capture app dev shell (Flutter + Kotlin + Android SDK)";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs {
        inherit system;
        config = {
          allowUnfree = true;
          android_sdk.accept_license = true;
        };
      };
      androidComposition = pkgs.androidenv.composeAndroidPackages {
        platformVersions = [ "35" "36" "37.0" ];
        buildToolsVersions = [ "35.0.0" "36.0.0" "37.0.0" ];
        includeEmulator = false;      # no camera in an emulator; test on a real phone via adb
        includeSystemImages = false;
        includeNDK = true;            # Flutter template pins this; Gradle cannot auto-install into the read-only store
        ndkVersions = [ "28.2.13676358" ];
        cmakeVersions = [ "3.22.1" ];
      };
      androidSdk = androidComposition.androidsdk;

      # Optional heavier shell (`nix develop .#emu`): emulator + system image, for testing without a phone.
      emuComposition = pkgs.androidenv.composeAndroidPackages {
        platformVersions = [ "35" ];
        includeEmulator = true;
        includeSystemImages = true;
        systemImageTypes = [ "google_apis" ];
        abiVersions = [ "x86_64" ];
        includeNDK = false;
      };
      emuSdk = emuComposition.androidsdk;
    in {
      devShells.${system} = {
      default = pkgs.mkShell {
        packages = [ pkgs.flutter pkgs.jdk17 androidSdk pkgs.gradle ];
        ANDROID_HOME = "${androidSdk}/libexec/android-sdk";
        ANDROID_SDK_ROOT = "${androidSdk}/libexec/android-sdk";
        JAVA_HOME = "${pkgs.jdk17}";
        shellHook = ''
          export GRADLE_OPTS="-Dorg.gradle.project.android.aapt2FromMavenOverride=$ANDROID_HOME/build-tools/35.0.0/aapt2"
          echo "scanner dev shell: flutter $(flutter --version --machine 2>/dev/null | head -c0)ready; ANDROID_HOME=$ANDROID_HOME"
        '';
      };

      emu = pkgs.mkShell {
        packages = [ emuSdk pkgs.jdk17 ];
        ANDROID_HOME = "${emuSdk}/libexec/android-sdk";
        ANDROID_SDK_ROOT = "${emuSdk}/libexec/android-sdk";
        JAVA_HOME = "${pkgs.jdk17}";
      };
      };
    };
}
