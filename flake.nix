{
  # The toolkit's development on Linux: the pinned Formula compiler, Shokado for the shaders, Rust for the native library,
  # the libraries the examples open, and what trame desktop_tests starts (Xvfb, openbox, Xorg's dummy driver, sway).
  #   nix develop                          then: ./build.sh ... or ./build/trame ci (or build, desktop_tests, release)
  # git and gh are the system's (gh with its own login).
  description = "A fast, native, immediate-mode GUI toolkit";

  # The binary cache that the CI fills: nix run and nix develop download what it already built.
  nixConfig = {
    extra-substituters = ["https://cache.froment.software"];
    extra-trusted-public-keys = ["homelab-cache-1:ZaUHSv8slKsAKc9kd0AGI8p1HUjUumfho7ShgUVlnUg="];
  };

  inputs = {
    nixpkgs.url = "https://flakehub.com/f/NixOS/nixpkgs/0.2605";
    formula = {
      url = "github:sachahjkl/formula/24c8346d71dbfab65ff078c67006ed383a6bb1fe";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    git-hooks = {
      url = "https://flakehub.com/f/cachix/git-hooks.nix/0.1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = {
    nixpkgs,
    formula,
    git-hooks,
    ...
  }: let
    system = "x86_64-linux";
    pkgs = nixpkgs.legacyPackages.${system};
    inherit (pkgs) lib;

    # The pinned self-hosted Formula compiler and its standard library (`share/formula/library`).
    formulaPkg = formula.packages.${system}.default;

    # Shokado, the shader compiler (src/md/infrastructure/shaders.md): bto-c, skd-link and skd-llc on PATH, and the standard
    # library's bytecode in share/shokado (the shell's SHOKADO_STD). One C library with no dependencies, built from its source
    # release; tools/trame fetch_shokado pins the same release's x86_64 Linux and Windows builds.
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

    # The toolkit's one native static library (native/trame: text, mermaid, webp, pdf, filesearch, jpeg) as its own derivation.
    # Source is restricted to ./native via lib.fileset so Formula, shader, doc, or tool edits never invalidate this build.
    # Downstream flakes importing Trame reuse $out/lib/libtrame_native.a straight from cache.froment.software.
    nativeRust = pkgs.stdenv.mkDerivation {
      pname = "trame-native";
      version = "0.1.0";
      src = lib.fileset.toSource {
        root = ./.;
        fileset = ./native;
      };
      cargoRoot = "native/trame";
      cargoDeps = pkgs.rustPlatform.importCargoLock {
        lockFile = ./native/trame/Cargo.lock;
      };
      nativeBuildInputs = [
        pkgs.cargo
        pkgs.rustc
        pkgs.rustPlatform.cargoSetupHook
      ];
      # Keep vendored static C libraries (libgit2, libz, libwebp) self-contained inside libtrame_native.a on nixpkgs 26.11+
      # where cargoSetupHook's cargoUseSystemLibs otherwise forces LIBGIT2_NO_VENDOR=1 and LIBZ_SYS_STATIC=0.
      dontCargoUseSystemLibs = true;
      buildPhase = ''
        runHook preBuild
        cargo build --release --offline --locked --lib \
          --manifest-path native/trame/Cargo.toml \
          --target-dir target \
          --no-default-features \
          --features text,mermaid,webp,pdf,filesearch,jpeg
        runHook postBuild
      '';
      installPhase = ''
        runHook preInstall
        mkdir -p $out/lib
        cp target/release/libtrame_native.a $out/lib/libtrame_native.a
        {
          for c in native/trame native/text native/mermaid native/a11y native/webp native/pdf native/filesearch native/jpeg; do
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

    # Zig, as tools/trame/native_vt.fm fetches it: its release by version and SHA-256 (nixpkgs 26.05 has no Zig 0.17).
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

    # Ghostty's terminal emulation (libghostty-vt, trame:vt), as tools/trame/native_vt.fm builds it: the commit of its tag
    # vt-1.0.0, ReleaseFast, for the target Formula links with. Its VT_STAMP is the one trame writes (VT_STAMP there).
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

    # What TRAME_NATIVE_PREBUILT names: the Rust library and libghostty-vt side by side in lib/, each with its stamp (STAMP,
    # VT_STAMP). Two derivations: a change of one builds only that one.
    native = pkgs.symlinkJoin {
      name = "trame-native-0.1.0";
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
      curl # trame:http on Linux (dlopen)
    ];

    # What trame desktop_tests starts and asks.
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
      formula = formulaPkg;
      inherit shokado native zig vt;
      native-rust = nativeRust;
      # the fonts the tests find, whatever the machine has (CI: FONTCONFIG_FILE=$(nix build .#test-fonts ...)): the text and
      # the color glyphs' tests look for these
      test-fonts = pkgs.makeFontsConf {fontDirectories = with pkgs; [dejavu_fonts noto-fonts-color-emoji];};
    };
    checks.${system}.pre-commit = preCommitCheck;
    formatter.${system} = pkgs.alejandra;

    devShells.${system}.default = pkgs.mkShell {
      # (dbus: dbus-daemon, the notifications' tests start a session bus of their own; curl: the shell's own, a system's curl
      # loads the shell's glibc through LD_LIBRARY_PATH and stops)
      # (libwebp: cwebp, which trame screenshots and trame site_build make the site's pictures light with)
      # (patchelf: trame file_picker_package gives the Linux release's binary the system's interpreter)
      # (unzip: trame fetch_shokado and trame fetch_d3d12 unpack pinned zip archives)
      packages = [formulaPkg shokado] ++ (with pkgs; [clang lld cargo rustc dbus curl libwebp patchelf unzip]) ++ desktops ++ preCommitCheck.enabledPackages;
      buildInputs = [pkgs.fontconfig];
      # (nix develop clears LD_LIBRARY_PATH when it is an attribute)
      shellHook =
        preCommitCheck.shellHook
        + ''
          export LD_LIBRARY_PATH=${lib.makeLibraryPath runtime}
          # (the renderer's tests: lavapipe, Mesa's Vulkan on the CPU, and the validation layer they run under,
          # TOOLKIT_VULKAN_VALIDATION=1; tools/run_tests and trame desktop_tests set both)
          export TRAME_TEST_LAVAPIPE=${pkgs.mesa}/share/vulkan/icd.d/lvp_icd.x86_64.json
          export VK_ADD_LAYER_PATH=${pkgs.vulkan-validation-layers}/share/vulkan/explicit_layer.d
          # (the bytecode of Bento's standard library, which tools/shaders links every shader with)
          export SHOKADO_STD=${shokado}/share/shokado/std.sbc
          export XORG_MODULES=${pkgs.xf86-video-dummy}/lib/xorg/modules,${pkgs.xorg-server}/lib/xorg/modules
        '';
    };
  };
}
