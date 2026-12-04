{
  # Linux development environment: pinned Formula compiler, tk automation tool, Shokado for shaders,
  # Rust for native/gt, Zig for libghostty-vt, runtime libraries, and virtual desktop tools.
  #   nix develop                          then: tk ci (or build, test, site, release)
  # git and gh are the system's (gh with its own login).
  description = "gui_toolkit: native immediate-mode user interface toolkit";

  # The binary cache that CI fills: nix run and nix develop download prebuilt derivations.
  nixConfig = {
    extra-substituters = ["https://cache.froment.software"];
    extra-trusted-public-keys = ["homelab-cache-1:ZaUHSv8slKsAKc9kd0AGI8p1HUjUumfho7ShgUVlnUg="];
  };

  inputs = {
    nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0.2605";
    git-hooks = {
      url = "https://flakehub.com/f/cachix/git-hooks.nix/0.1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    formula = {
      url = "github:sachahjkl/formula/v0.5.1";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.git-hooks.follows = "git-hooks";
    };
  };

  outputs = {
    nixpkgs,
    git-hooks,
    formula,
    ...
  }: let
    system = "x86_64-linux";
    pkgs = nixpkgs.legacyPackages.${system};
    inherit (pkgs) lib;

    # Shokado, the Bento shader compiler (src/md/infrastructure/shaders.md): bto-c, skd-link and skd-llc on PATH,
    # and the standard library's bytecode in share/shokado (the shell's SHOKADO_STD).
    shokado = pkgs.stdenv.mkDerivation {
      pname = "shokado";
      version = "0.1.0-alpha";
      src = pkgs.fetchFromGitHub {
        owner = "shokado";
        repo = "shokado";
        tag = "0.1.0-alpha";
        hash = "sha256-IxhxzMkg2C14SkWewXKm2UJGTkAOFkrQe2LqRiq/nuk=";
      };
      makeFlags = ["RELEASE=1" "PIN_GLIBC=true"];
      buildFlags = ["bin"];
      enableParallelBuilding = true;
      installPhase = ''
        mkdir -p $out/bin $out/share/shokado
        for t in bto-c skd-link skd-llc skd-dis skd-val; do install -m 755 .build/release/bin/$t $out/bin/; done
        install -m 644 .build/release/std.sbc COPYRIGHT VERSION $out/share/shokado/
      '';
    };

    # Layer 3 Rust native library (native/gt: text, mermaid, a11y, webp, pdf, filesearch, jpeg).
    # Source is restricted to ./native via lib.fileset so Formula, shader, doc, or tool edits never invalidate this build.
    # Downstream flakes importing gui_toolkit reuse $out/lib/libgt_native.{a,so} from cache.froment.software.
    nativeRust = pkgs.stdenv.mkDerivation {
      pname = "gt-native";
      version = "0.1.0";
      src = lib.fileset.toSource {
        root = ./.;
        fileset = ./native;
      };
      cargoRoot = "native/gt";
      cargoDeps = pkgs.rustPlatform.importCargoLock {
        lockFile = ./native/gt/Cargo.lock;
      };
      nativeBuildInputs = [
        pkgs.cargo
        pkgs.rustc
        pkgs.rustPlatform.cargoSetupHook
      ];
      # Keep vendored static C libraries (libgit2, libz, libwebp) self-contained inside libgt_native.a on nixpkgs 26.11+
      # where cargoSetupHook's cargoUseSystemLibs otherwise forces LIBGIT2_NO_VENDOR=1 and LIBZ_SYS_STATIC=0.
      dontCargoUseSystemLibs = true;
      buildPhase = ''
        runHook preBuild
        cargo build --release --offline --locked --lib \
          --manifest-path native/gt/Cargo.toml \
          --target-dir target \
          --no-default-features \
          --features text,mermaid,a11y,webp,pdf,filesearch,jpeg
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        mkdir -p $out/lib
        cp target/release/libgt_native.a $out/lib/libgt_native.a
        cp target/release/libgt_native.so $out/lib/libgt_native.so
        {
          for c in native/gt native/text native/mermaid native/a11y native/webp native/pdf native/filesearch native/jpeg; do
            printf '%s\n' "$c/Cargo.toml" "$c/Cargo.lock"
            find "$c/src" -type f
          done | LC_ALL=C sort | while IFS= read -r f; do
            cat "$f"
          done
          printf '%s' "text,mermaid,a11y,webp,pdf,filesearch,jpeg"
        } | sha256sum | awk '{print $1}' > $out/lib/STAMP
        runHook postInstall
      '';
    };

    # Zig 0.17.0, pinned by version and SHA-256 to build Ghostty's libghostty-vt.
    zig = pkgs.stdenvNoCC.mkDerivation {
      pname = "zig";
      version = "0.17.0";
      src = pkgs.fetchurl {
        url = "https://ziglang.org/download/0.17.0/zig-x86_64-linux-0.17.0.tar.xz";
        sha256 = "1cbe9df9f27e6b78d14ccbca43b6703a404ef79ef1c463de901d7f088d4e2026";
      };
      dontConfigure = true;
      dontBuild = true;
      dontFixup = true;
      installPhase = ''
        mkdir -p $out/lib/zig $out/bin
        cp -r . $out/lib/zig
        ln -s $out/lib/zig/zig $out/bin/zig
      '';
    };

    # Ghostty's terminal emulation (libghostty-vt, gt:vt_ghostty): tag vt-1.0.0, ReleaseFast.
    ghosttyCommit = "0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec";
    ghosttySrc = pkgs.fetchFromGitHub {
      owner = "ghostty-org";
      repo = "ghostty";
      rev = ghosttyCommit;
      hash = "sha256-XHatB+PU7Os1/inapleBdUThGCAGhRnqT0o0EWpNa3s=";
    };
    ghosttyDeps = pkgs.stdenvNoCC.mkDerivation {
      name = "ghostty-vt-1.0.0-zig-packages";
      src = ghosttySrc;
      nativeBuildInputs = [zig];
      dontConfigure = true;
      dontFixup = true;
      SSL_CERT_FILE = "${pkgs.cacert}/etc/ssl/certs/ca-bundle.crt";
      buildPhase = ''
        export HOME="$TMPDIR"
        export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
        zig build --fetch=all
      '';
      installPhase = ''
        cp -r "$ZIG_GLOBAL_CACHE_DIR/p" $out
      '';
      outputHashMode = "recursive";
      outputHashAlgo = "sha256";
      outputHash = "sha256-FCYhIMDe9KNa1Qz2iZ5cfK1U+QwDGt6DdP1Wa3DpiEI=";
    };
    vt = pkgs.stdenvNoCC.mkDerivation {
      pname = "libghostty-vt";
      version = "1.0.0";
      src = ghosttySrc;
      nativeBuildInputs = [zig];
      dontConfigure = true;
      dontFixup = true;
      buildPhase = ''
        runHook preBuild
        export HOME="$TMPDIR"
        # the fetched packages as Zig's own cache has them
        export ZIG_GLOBAL_CACHE_DIR="$TMPDIR/zig-cache"
        mkdir -p "$ZIG_GLOBAL_CACHE_DIR"
        cp -r ${ghosttyDeps} "$ZIG_GLOBAL_CACHE_DIR/p"
        chmod -R u+w "$ZIG_GLOBAL_CACHE_DIR"
        zig build -Demit-lib-vt=true -Doptimize=ReleaseFast -Dtarget=x86_64-linux-gnu
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        install -Dm644 "$(find zig-out/lib -name libghostty-vt.a | head -1)" $out/lib/libghostty-vt.a
        echo "ghostty ${ghosttyCommit} zig 0.17.0 x86_64-linux-gnu ReleaseFast" > $out/lib/VT_STAMP
        runHook postInstall
      '';
    };

    # Shared library wrapper over libghostty-vt.a for dynamic ELF64 Formula FFI (`gt:vt_ghostty`).
    vtShared =
      pkgs.runCommand "libghostty-vt-shared-1.0.0" {
        nativeBuildInputs = [pkgs.stdenv.cc];
      } ''
        mkdir -p $out/lib
        cc -shared -Wl,--whole-archive ${vt}/lib/libghostty-vt.a -Wl,--no-whole-archive -o $out/lib/libghostty-vt.so
      '';

    # What GT_NATIVE_PREBUILT names: native/gt (Rust) and libghostty-vt (Zig) side by side in lib/.
    native = pkgs.symlinkJoin {
      name = "gt-native-0.1.0";
      paths = [nativeRust vt vtShared];
    };

    # Runtime libraries opened with dlopen by Vulkan/Wayland/X11/desktop backends and tests.
    runtime = with pkgs; [
      vulkan-loader
      mesa
      libxkbcommon
      wayland
      libx11
      libxcb
      libxcb-cursor
      fontconfig
      freetype
      dbus
      librsvg
      cairo
      glib
    ];

    # Virtual desktop tools for headless X11/Wayland tests.
    desktops = with pkgs; [
      xvfb
      xorg-server
      xf86-video-dummy
      openbox
      xdotool
      xclip
      xprop
      xwininfo
      xrandr
      sway
      wl-clipboard
      wtype
    ];

    formulaPkg = formula.packages.${system}.default;

    # Pure-Formula project automation tool (`tools/tk`), built with the pinned Formula compiler.
    tk = pkgs.stdenvNoCC.mkDerivation {
      pname = "tk";
      version = "0.1.0";
      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./tools/tk
          ./src
        ];
      };
      nativeBuildInputs = [formulaPkg pkgs.makeWrapper];
      dontConfigure = true;
      dontFixup = true;
      buildPhase = ''
        runHook preBuild
        formula --release --collection gt=src --out "$TMPDIR/out" build tools/tk/build.fm
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        install -Dm755 "$TMPDIR/out/tk" "$out/bin/tk"
        wrapProgram "$out/bin/tk" --set-default FORMULA_BIN "${formulaPkg}/bin/formula"
        runHook postInstall
      '';
    };

    # Pure-Formula unit test suite (`src/` + `tests/`) run in debug, `--release`, and Modus `.module` modes.
    formulaTests =
      pkgs.runCommand "gt-formula-tests" {
        nativeBuildInputs = [formulaPkg pkgs.gitMinimal];
      } ''
        export HOME="$TMPDIR"
        cp -r ${
          lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [./src ./tests];
          }
        } "$TMPDIR/work"
        chmod -R u+w "$TMPDIR/work"
        cd "$TMPDIR/work"
        for suite in tests tests/app_runtime tests/layer1_media tests/toolbox_site tests/domain_packages tests/remaining_core tests/draw_and_ui_extras tests/pictures_release; do
          formula --collection gt=src test "$suite"
          formula --release --collection gt=src test "$suite"
        done
        formula --collection gt=src --target modus build tests/modus_layer1/layer1_modus.fm -o "$TMPDIR/gt_layer1.module"
        formula --release --collection gt=src --target modus build tests/modus_layer1/layer1_modus.fm -o "$TMPDIR/gt_layer1_release.module"
        formula --collection gt=src --target modus build tests/layer1_media/modus/entry.fm -o "$TMPDIR/gt_layer1_media.module"
        touch "$out"
      '';

    preCommitCheck = git-hooks.lib.${system}.run {
      package = pkgs.prek;
      src = ./.;
      hooks = {
        alejandra.enable = true;
        deadnix.enable = true;
        statix.enable = true;
      };
    };
  in {
    packages.${system} = {
      inherit shokado tk native zig vt;
      default = tk;
      formula = formulaPkg;
      vt-shared = vtShared;
      native-rust = nativeRust;
      # Deterministic fonts for headless text and color-emoji tests (CI: FONTCONFIG_FILE=$(nix build .#test-fonts ...)).
      test-fonts = pkgs.makeFontsConf {fontDirectories = with pkgs; [dejavu_fonts noto-fonts-color-emoji];};
    };
    checks.${system} = {
      pre-commit = preCommitCheck;
      formula_tests = formulaTests;
    };
    formatter.${system} = pkgs.alejandra;

    devShells.${system}.default = pkgs.mkShell {
      packages = [formulaPkg tk shokado zig] ++ (with pkgs; [cargo rustc dbus libwebp patchelf unzip]) ++ desktops ++ preCommitCheck.enabledPackages;
      buildInputs = [pkgs.fontconfig];
      shellHook =
        preCommitCheck.shellHook
        + ''
          export LD_LIBRARY_PATH=${lib.makeLibraryPath runtime}
          export TOOLKIT_TEST_LAVAPIPE=${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.x86_64.json
          export VK_ADD_LAYER_PATH=${pkgs.vulkan-validation-layers}/share/vulkan/explicit_layer.d
          export SHOKADO_STD=${shokado}/share/shokado/std.sbc
          export XORG_MODULES=${pkgs.xf86-video-dummy}/lib/xorg/modules,${pkgs.xorg-server}/lib/xorg/modules
        '';
    };
  };
}
