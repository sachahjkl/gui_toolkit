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
  };

  outputs = {
    nixpkgs,
    git-hooks,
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
    native = pkgs.stdenv.mkDerivation {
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
      inherit odin shokado native;
      # the fonts the tests find, whatever the machine has (CI: FONTCONFIG_FILE=$(nix build .#test-fonts ...)): the text and
      # the color glyphs' tests look for these
      test-fonts = pkgs.makeFontsConf {fontDirectories = with pkgs; [dejavu_fonts noto-fonts-color-emoji];};
    };
    checks.${system}.pre-commit = preCommitCheck;
    formatter.${system} = pkgs.alejandra;

    devShells.${system}.default = pkgs.mkShell {
      # (dbus: dbus-daemon, the notifications' tests start a session bus of their own; curl: the shell's own, a system's curl
      # loads the shell's glibc through LD_LIBRARY_PATH and stops)
      # (libwebp: cwebp, which tk screenshots and tk site_build make the site's pictures light with)
      # (patchelf: tk file_picker_package gives the Linux release's binary the system's interpreter)
      # (unzip: tk fetch_shokado and tk fetch_d3d12 unpack pinned zip archives)
      packages = [odin shokado] ++ (with pkgs; [cargo rustc dbus curl libwebp patchelf unzip]) ++ desktops ++ preCommitCheck.enabledPackages;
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
