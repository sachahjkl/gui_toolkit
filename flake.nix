{
  # The toolkit's development on Linux: the pinned Odin, Shokado for the shaders, Rust for the native library,
  # the libraries the examples open, and what tk desktop_tests starts (Xvfb, openbox, Xorg's dummy driver, sway).
  #   nix develop                          then: odin run tools/tk -- ci (or build, desktop_tests, release)
  # git and gh are the system's (gh with its own login).
  description = "gui_toolkit: a fast, native, immediate-mode GUI toolkit in Odin";

  # The binary cache that the CI fills: nix run and nix develop download what it already built.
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
      url = "github:sachahjkl/formula/v0.4.3";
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

    # The compiler the toolkit is written for (README: dev-2026-11a). It is statically linked: nothing to patch.
    odin = pkgs.stdenv.mkDerivation {
      pname = "odin";
      version = "dev-2026-11a";
      src = pkgs.fetchurl {
        url = "https://github.com/odin-lang/Odin/releases/download/dev-2026-11a/odin-linux-amd64-dev-2026-11a.tar.gz";
        sha256 = "65c9f6e97d6f8a30930e151f270ce5aeaa98fe8b2ba49fe067394e2af04f7618";
      };
      nativeBuildInputs = [pkgs.makeWrapper];
      dontBuild = true;
      dontStrip = true;
      dontPatchELF = true;
      installPhase = ''
        mkdir -p $out/lib/odin $out/bin
        cp -r . $out/lib/odin
        makeWrapper $out/lib/odin/odin $out/bin/odin --set-default ODIN_ROOT $out/lib/odin/ --prefix PATH : ${lib.makeBinPath [pkgs.clang pkgs.lld]}
      '';
    };

    # Shokado, the shader compiler (src/md/infrastructure/shaders.md): bto-c, skd-link and skd-llc on PATH, and the standard
    # library's bytecode in share/shokado (the shell's SHOKADO_STD). One C library with no dependencies, built from its source
    # release; tools/tk fetch_shokado pins the same release's x86_64 Linux and Windows builds.
    # (PIN_GLIBC: the release build pins glibc's symbol versions with a Python script, for binaries that run on any
    # distribution; a Nix build runs on its own glibc.)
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

    # The toolkit's one native static library (native/gt: text, mermaid, webp, pdf, filesearch, jpeg) as its own derivation.
    # Source is restricted to ./native via lib.fileset so Odin, shader, doc, or tool edits never invalidate this build.
    # Downstream flakes importing gui_toolkit reuse $out/lib/libgt_native.a straight from cache.froment.software.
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
          --features text,mermaid,webp,pdf,filesearch,jpeg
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
          printf '%s' "text,mermaid,webp,pdf,filesearch,jpeg"
        } | sha256sum | awk '{print $1}' > $out/lib/STAMP
        runHook postInstall
      '';
    };

    # Zig, as tools/tk/native_vt.odin fetches it: its release by version and SHA-256 (nixpkgs 26.05 has no Zig 0.17).
    # A static binary: nothing to patch.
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

    # Ghostty's terminal emulation (libghostty-vt, gt:vt), as tools/tk/native_vt.odin builds it: the commit of its tag
    # vt-1.0.0, ReleaseFast, for the target Odin links with. Its VT_STAMP is the one tk writes (VT_STAMP there).
    ghosttyCommit = "0fa3d577a5614150ff8e2c152de5fb9d5c6d2dec";
    ghosttySrc = pkgs.fetchFromGitHub {
      owner = "ghostty-org";
      repo = "ghostty";
      rev = ghosttyCommit;
      hash = "sha256-XHatB+PU7Os1/inapleBdUThGCAGhRnqT0o0EWpNa3s=";
    };
    # The packages of its build.zig.zon, fetched once (a fixed output): its build makes no request.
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

    # What GT_NATIVE_PREBUILT names: the Rust library and libghostty-vt side by side in lib/, each with its stamp (STAMP,
    # VT_STAMP). Two derivations: a change of one builds only that one.
    native = pkgs.symlinkJoin {
      name = "gt-native-0.1.0";
      paths = [nativeRust vt];
    };

    # What the examples and the tests open with dlopen.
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
      librsvg # the SVG icons of the icon themes (desktop.file_icon)
      cairo
      glib
      curl # tk_http on Linux (dlopen)
    ];

    # What tk desktop_tests starts and asks.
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

    # Pure-Formula project automation tool (`tools/tk_fm`), built with the pinned Formula compiler.
    tkFm = pkgs.stdenvNoCC.mkDerivation {
      pname = "tk_fm";
      version = "0.1.0";
      src = lib.fileset.toSource {
        root = ./.;
        fileset = lib.fileset.unions [
          ./tools/tk_fm
          ./src_fm
        ];
      };
      nativeBuildInputs = [formulaPkg pkgs.makeWrapper];
      dontConfigure = true;
      dontFixup = true;
      buildPhase = ''
        runHook preBuild
        formula --release --collection gt=src_fm --out "$TMPDIR/out" build tools/tk_fm/build.fm
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        install -Dm755 "$TMPDIR/out/tk_fm" "$out/bin/tk_fm"
        wrapProgram "$out/bin/tk_fm" --set-default FORMULA_BIN "${formulaPkg}/bin/formula"
        runHook postInstall
      '';
    };

    # Pure-Formula unit test suite (`src_fm/` + `tests_fm/`) run in both debug and `--release` modes.
    formulaTests =
      pkgs.runCommand "gt-formula-tests" {
        nativeBuildInputs = [formulaPkg pkgs.gitMinimal];
      } ''
        export HOME="$TMPDIR"
        cp -r ${
          lib.fileset.toSource {
            root = ./.;
            fileset = lib.fileset.unions [./src_fm ./tests_fm];
          }
        } "$TMPDIR/work"
        chmod -R u+w "$TMPDIR/work"
        cd "$TMPDIR/work"
        for suite in tests_fm tests_fm/app_runtime tests_fm/layer1_media tests_fm/toolbox_site tests_fm/domain_packages tests_fm/remaining_core tests_fm/draw_and_ui_extras tests_fm/pictures_release; do
          formula --collection gt=src_fm test "$suite"
          formula --release --collection gt=src_fm test "$suite"
        done
        formula --collection gt=src_fm --target modus build tests_fm/modus_layer1/layer1_modus.fm -o "$TMPDIR/gt_layer1.module"
        formula --release --collection gt=src_fm --target modus build tests_fm/modus_layer1/layer1_modus.fm -o "$TMPDIR/gt_layer1_release.module"
        formula --collection gt=src_fm --target modus build tests_fm/layer1_media/modus/entry.fm -o "$TMPDIR/gt_layer1_media.module"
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
      inherit odin shokado native zig vt;
      formula = formulaPkg;
      tk_fm = tkFm;
      native-rust = nativeRust;
      # the fonts the tests find, whatever the machine has (CI: FONTCONFIG_FILE=$(nix build .#test-fonts ...)): the text and
      # the color glyphs' tests look for these
      test-fonts = pkgs.makeFontsConf {fontDirectories = with pkgs; [dejavu_fonts noto-fonts-color-emoji];};
    };
    checks.${system} = {
      pre-commit = preCommitCheck;
      formula_tests = formulaTests;
    };
    formatter.${system} = pkgs.alejandra;

    devShells.${system}.default = pkgs.mkShell {
      # (dbus: dbus-daemon, the notifications' tests start a session bus of their own; curl: the shell's own, a system's curl
      # loads the shell's glibc through LD_LIBRARY_PATH and stops)
      # (libwebp: cwebp, which tk screenshots and tk site_build make the site's pictures light with)
      # (patchelf: tk file_picker_package gives the Linux release's binary the system's interpreter)
      # (unzip: tk fetch_shokado and tk fetch_d3d12 unpack pinned zip archives)
      packages = [odin shokado formulaPkg tkFm] ++ (with pkgs; [cargo rustc dbus curl libwebp patchelf unzip]) ++ desktops ++ preCommitCheck.enabledPackages;
      buildInputs = [pkgs.fontconfig];
      # (nix develop clears LD_LIBRARY_PATH when it is an attribute)
      shellHook =
        preCommitCheck.shellHook
        + ''
          export LD_LIBRARY_PATH=${lib.makeLibraryPath runtime}
          # (the renderer's tests: lavapipe, Mesa's Vulkan on the CPU, and the validation layer they run under,
          # TOOLKIT_VULKAN_VALIDATION=1; tools/run_tests and tk desktop_tests set both)
          export TOOLKIT_TEST_LAVAPIPE=${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.x86_64.json
          export VK_ADD_LAYER_PATH=${pkgs.vulkan-validation-layers}/share/vulkan/explicit_layer.d
          # (the bytecode of Bento's standard library, which tools/shaders links every shader with)
          export SHOKADO_STD=${shokado}/share/shokado/std.sbc
          export XORG_MODULES=${pkgs.xf86-video-dummy}/lib/xorg/modules,${pkgs.xorg-server}/lib/xorg/modules
        '';
    };
  };
}
