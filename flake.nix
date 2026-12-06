{
  description = "V-Sekai fabric-rx game client: Godot export templates, double precision";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    # The assembled engine of an entities-zone release. Pin a v0.0.0- tag, never dev/latest-tag, which
    # moves; checks.engine-pin refuses a pin whose commit is not the tag's.
    engine = {
      url = "github:V-Sekai-fire/entities-zone/v0.0.0-20261113200510-2bb0aa62247c";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      engine,
    }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      lib = pkgs.lib;

      engineTag = "v0.0.0-20261113200510-2bb0aa62247c";
      engineRev = "2bb0aa62247c4e0d9f7427ab5e04498fba081754";
      # A Go pseudo-version, as the releases are tagged: commit time in UTC, then 12 hex digits. The
      # templates take it from the engine only, so a commit to this project does not rebuild them.
      engineVersion = "v0.0.0-${engine.lastModifiedDate}-${builtins.substring 0 12 engine.rev}";

      # The client takes the same scheme from the fabric-rx commit being built. A tree with changes has
      # no rev, so its version ends in -dirty, which checks.client-version refuses.
      clientVersion =
        if self ? rev then
          "v0.0.0-${self.lastModifiedDate}-${builtins.substring 0 12 self.rev}"
        else
          "v0.0.0-${self.lastModifiedDate}-${
            builtins.substring 0 12 (self.dirtyRev or "000000000000")
          }-dirty";

      # As in build-containers, every scons call reads its precision from SCONSFLAGS.
      sconsPrecision = "precision=double";

      # modules/sqlite links the FoundationDB client on Windows x86_64. These are the files
      # entities-zone's release builds take, through datasource-foundationdb's fdb-client action.
      fdbRelease = "7.3.79-weftspun-dev.2";
      fdbUrl =
        name:
        "https://github.com/V-Sekai-fire/datasource-foundationdb/releases/download/${fdbRelease}/${name}";
      fdbClient = pkgs.stdenv.mkDerivation {
        pname = "foundationdb-client";
        version = fdbRelease;
        # The installer holds the headers on every OS, and the Windows import library and DLL.
        src = pkgs.fetchurl {
          url = fdbUrl "foundationdb-7.3.79-SNAPSHOT-x64.msi";
          sha256 = "a1d7f8529234bcb2ed67185e397cf4dd41c8ef989a1c565a6a0194fb2c6cff38";
        };
        nativeBuildInputs = [ pkgs.msitools ];
        unpackPhase = ''
          msiextract -C msi "$src" > /dev/null
        '';
        installPhase = ''
          mkdir -p "$out/include" "$out/lib/windows"
          cp -r msi/PFiles/foundationdb/include/foundationdb "$out/include/"
          install -m644 msi/PFiles/foundationdb/lib/foundationdb/fdb_c.lib "$out/lib/windows/fdb_c.lib"
          install -m644 msi/PFiles/foundationdb/bin/fdb_c.dll "$out/lib/windows/fdb_c.dll"
        '';
      };

      # The toolchains come from nixpkgs. Windows uses the MinGW-w64 GCC cross compiler: libriscv
      # (modules/sandbox) and the FoundationDB VFS (modules/sqlite) build only with MinGW on Windows.
      # It links the UCRT, since picoquic calls _dupenv_s, which msvcrt.dll does not export.
      mingw = pkgs.pkgsCross.ucrt64;
      sconsTools = [
        pkgs.scons
        pkgs.python3
        # SConstruct asks pkg-config about every platform while it reads the build files.
        pkgs.pkg-config
      ];

      # Builds the pinned engine tree as it is: the tree after the build must hold every file of the
      # pin with the same bytes, as build-containers requires of its checkout. dirtyTree plants a change
      # that must fail that check.
      mkEngineBuild =
        {
          pname,
          stdenv ? pkgs.stdenv,
          sconsFlags,
          nativeBuildInputs ? [ ],
          precision ? sconsPrecision,
          dirtyTree ? false,
          preBuild ? "",
          ...
        }@args:
        stdenv.mkDerivation (
          removeAttrs args [
            "stdenv"
            "sconsFlags"
            "precision"
            "dirtyTree"
          ]
          // {
            inherit pname;
            version = lib.removePrefix "v" engineVersion;
            src = engine;
            nativeBuildInputs = sconsTools ++ nativeBuildInputs;
            env.SCONSFLAGS = precision;

            enableParallelBuilding = true;
            dontStrip = true;

            configurePhase = ''
              runHook preConfigure
              # Store sources are dated 1970, and a template zip cannot hold files before 1980.
              find . -type f -exec touch -d @${toString engine.lastModified} {} +
              (cd ${engine} && find . -type f -print0 | sort -z | xargs -0 sha256sum) > "$TMPDIR/pinned.sha256"
              runHook postConfigure
            '';

            preBuild =
              preBuild
              + lib.optionalString dirtyTree ''
                echo "planted change" >> README.md
              '';

            buildPhase = ''
              runHook preBuild
              echo "SCONSFLAGS=$SCONSFLAGS"
              # SCons gives the compiler a clean environment; the Nix compiler wrapper reads NIX_*.
              scons -j"$NIX_BUILD_CORES" ${lib.escapeShellArgs sconsFlags} \
                import_env_vars="$(env | grep -o '^NIX_[A-Za-z0-9_]*' | paste -sd, -)"
              if ! sha256sum --quiet --strict -c "$TMPDIR/pinned.sha256"; then
                echo "error: the engine tree is not ${engineRev} unchanged after the build" >&2
                exit 1
              fi
              runHook postBuild
            '';
          }
        );

      buildInfo = sconsFlags: ''
        echo "engine: ${engineVersion} (${engine.rev})"
        echo "SCONSFLAGS: $SCONSFLAGS"
        echo "scons flags: ${lib.concatStringsSep " " sconsFlags}"
        echo "nixpkgs: ${nixpkgs.rev or "unknown"}"
      '';

      mkWindowsTemplateBuild =
        {
          precision ? sconsPrecision,
          dirtyTree ? false,
        }:
        let
          sconsFlags = [
            "platform=windows"
            "arch=x86_64"
            "use_mingw=yes"
            "target=template_release"
            "production=yes"
            # LTO of the whole engine with GCC needs more memory than a CI runner has.
            "lto=none"
            # D3D12 needs the Agility SDK and Mesa NIR, which are not in nixpkgs; Vulkan stays.
            "d3d12=no"
            "fdb_include=${fdbClient}/include/foundationdb"
            "fdb_libpath=${fdbClient}/lib/windows"
          ];
        in
        mkEngineBuild {
          pname = "godot-windows-template-x86_64";
          stdenv = mingw.stdenv;
          inherit sconsFlags precision dirtyTree;
          depsBuildBuild = [ pkgs.stdenv.cc ];
          buildInputs = [ mingw.windows.pthreads ];
          preBuild = ''
            $CC --version | head -n 1 | tee "$TMPDIR/cc-version"
          '';
          installPhase = ''
            runHook preInstall
            for exe in bin/godot.windows.template_release.*.exe; do
              case "$exe" in
                *.console.exe) install -Dm755 "$exe" "$out/windows_release_x86_64_console.exe" ;;
                *) install -Dm755 "$exe" "$out/windows_release_x86_64.exe" ;;
              esac
            done
            install -Dm644 ${fdbClient}/lib/windows/fdb_c.dll "$out/fdb_c.dll"
            {
              ${buildInfo sconsFlags}
              echo "compiler: $(cat "$TMPDIR/cc-version")"
            } > "$out/build-info.txt"
            runHook postInstall
          '';
        };

      # The template must be a 64-bit Windows program and double precision. The file type proves the
      # first; for the second it runs under Wine and asks the engine for its "double" feature tag,
      # since no string or symbol in the binary tells the precision apart.
      checkWindowsTemplate =
        build:
        pkgs.runCommand "${build.pname}-checked"
          {
            nativeBuildInputs = [
              pkgs.file
              pkgs.wineWow64Packages.minimal
            ];
            inherit (build) version;
          }
          ''
            exe=${build}/windows_release_x86_64.exe
            file -b "$exe" | tee "$TMPDIR/file-type"
            if ! grep -q '^PE32+ executable.*x86-64' "$TMPDIR/file-type"; then
              echo "error: $exe is not a PE32+ x86-64 executable" >&2
              exit 1
            fi

            export HOME="$TMPDIR/home" WINEPREFIX="$TMPDIR/wine" WINEDEBUG=-all
            # A release template takes no --path and no --script: it runs the main scene of the
            # project.godot beside the executable.
            mkdir -p "$HOME" project
            cp ${build}/windows_release_x86_64_console.exe ${build}/windows_release_x86_64.exe ${build}/fdb_c.dll project/
            cat > project/project.godot <<'EOF'
            config_version=5

            [application]

            run/main_scene="res://features.tscn"
            EOF
            cat > project/features.tscn <<'EOF'
            [gd_scene load_steps=2 format=3]

            [ext_resource type="Script" path="res://features.gd" id="1"]

            [node name="Features" type="Node"]
            script = ExtResource("1")
            EOF
            cat > project/features.gd <<'EOF'
            extends Node

            func _ready():
            	var path := OS.get_executable_path().get_base_dir().path_join("features.txt")
            	var file := FileAccess.open(path, FileAccess.WRITE)
            	file.store_line("64=%s double=%s single=%s" % [OS.has_feature("64"), OS.has_feature("double"), OS.has_feature("single")])
            	file.close()
            	get_tree().quit()
            EOF
            wineboot --init > /dev/null 2>&1 || true
            # An error dialog would wait for a click that never comes, so the run has a time limit.
            (cd project && timeout 120 wine windows_release_x86_64_console.exe --headless) > "$TMPDIR/wine.log" 2>&1 || true
            if [ ! -f project/features.txt ]; then
              cat "$TMPDIR/wine.log" >&2
              echo "error: the template did not run under Wine" >&2
              exit 1
            fi
            cat project/features.txt
            if ! grep -qx '64=true double=true single=false' project/features.txt; then
              echo "error: $exe is not a 64-bit double-precision build" >&2
              exit 1
            fi
            cp -r ${build} "$out"
          '';
      mkWindowsTemplate = args: checkWindowsTemplate (mkWindowsTemplateBuild args);

      windowsTemplate = mkWindowsTemplate { };

      # The template build depends on the engine only, so a client commit does not rebuild it. This
      # links its files and records the client version beside them.
      mkTemplateRelease =
        name: template:
        pkgs.runCommand "fabric-rx-${name}-${lib.removePrefix "v" clientVersion}"
          { version = lib.removePrefix "v" clientVersion; }
          ''
            mkdir -p "$out"
            for file in ${template}/*; do
              ln -s "$file" "$out/$(basename "$file")"
            done
            rm "$out/build-info.txt"
            { cat ${template}/build-info.txt; echo "client: ${clientVersion}"; } > "$out/build-info.txt"
            echo "${clientVersion}" > "$out/client-version.txt"
          '';

      # The WebGPU driver compiles with emscripten's emdawnwebgpu port, which emcc would download during
      # the build. The version and hash are those that nixpkgs' emscripten pins in
      # tools/ports/emdawnwebgpu.py.
      emdawnwebgpuVersion = "v20260423.175430";
      emdawnwebgpuUrl = "https://github.com/google/dawn/releases/download/${emdawnwebgpuVersion}/emdawnwebgpu_pkg-${emdawnwebgpuVersion}.zip";
      emdawnwebgpu = pkgs.fetchurl {
        url = emdawnwebgpuUrl;
        sha512 = "42784f70b67197c614322f9fabb0f1dc64228a0de10e88f99941fa9d29bee9ad6683f4651d4eefd5a7a9fbd1f976eb522b190b683219ed1793e9b531c602ffa6";
      };

      # Without threads, because a static page host cannot send the COOP/COEP headers that threads need.
      # The renderer is WebGPU, and WebXR runs on it.
      webTemplateBuild =
        let
          sconsFlags = [
            "platform=web"
            "target=template_release"
            "threads=no"
            "production=yes"
            "webgpu=yes"
            # The fewest components to start with: the WebGPU renderer and godot-sandbox. A module is
            # added only when a step needs it.
            "modules_enabled_by_default=no"
            "module_sandbox_enabled=yes"
            # The WebGPU renderer compiles shaders GLSL to SPIR-V with glslang at run time, then to WGSL
            # with tint, so it renders nothing without this module.
            "module_glslang_enabled=yes"
          ];
        in
        mkEngineBuild {
          pname = "godot-web-template-nothreads-webgpu";
          inherit sconsFlags;
          nativeBuildInputs = [
            pkgs.emscripten
            pkgs.unzip
          ];
          # The store cache is read only, and emcc writes the libraries it builds on demand. The port is
          # unpacked with the marker emcc writes, so emcc takes it as already fetched.
          preBuild = ''
            cp -r --no-preserve=mode ${pkgs.emscripten}/share/emscripten/cache "$TMPDIR/emscripten-cache"
            export EM_CACHE="$TMPDIR/emscripten-cache"
            mkdir -p "$EM_CACHE/ports/emdawnwebgpu"
            unzip -q ${emdawnwebgpu} -d "$EM_CACHE/ports/emdawnwebgpu"
            echo "${emdawnwebgpuUrl}" > "$EM_CACHE/ports/emdawnwebgpu/.emscripten_url"
            emcc --version | head -n 1 | tee "$TMPDIR/cc-version"
          '';
          doCheck = true;
          checkPhase = ''
            runHook preCheck
            ${webTemplateMarkers} bin/godot.web.template_release.double.wasm32.nothreads.zip
            runHook postCheck
          '';
          # The name the editor looks for in its export templates folder.
          installPhase = ''
            runHook preInstall
            install -Dm644 bin/godot.web.template_release.double.wasm32.nothreads.zip "$out/web_nothreads_release.zip"
            {
              ${buildInfo sconsFlags}
              echo "compiler: $(cat "$TMPDIR/cc-version")"
              echo "renderer: WebGPU (emdawnwebgpu ${emdawnwebgpuVersion}); JSPI: yes"
            } > "$out/build-info.txt"
            runHook postInstall
          '';
        };

      # The web template must hold the WebGPU driver, JSPI (which that driver needs) and godot-sandbox.
      # scons only warns about an option it does not know, and the web platform falls back to WebGL 2 by
      # itself, so the linked godot.js is the evidence, and godot.wasm holds the ELFScript class name.
      webTemplateMarkers = pkgs.writeShellScript "web-template-markers" ''
        set -eu
        js=$(mktemp)
        ${pkgs.unzip}/bin/unzip -p "$1" godot.js > "$js"
        missing=""
        for marker in WebAssembly.Suspending WebAssembly.promising requestAdapter emwgpu; do
          ${pkgs.gnugrep}/bin/grep -q "$marker" "$js" || missing="$missing $marker"
        done
        ${pkgs.unzip}/bin/unzip -p "$1" godot.wasm | ${pkgs.gnugrep}/bin/grep -aq ELFScript || missing="$missing sandbox(ELFScript)"
        if [ -n "$missing" ]; then
          echo "error: $1 lacks:$missing" >&2
          exit 1
        fi
      '';

      # A shell per toolchain, with the precision in SCONSFLAGS as build-containers sets it.
      mkShell =
        packages: extra:
        pkgs.mkShell (
          {
            packages = sconsTools ++ packages;
            SCONSFLAGS = sconsPrecision;
          }
          // extra
        );
    in
    {
      packages.${system} = {
        windows-template-x86_64-double = mkTemplateRelease "windows-template-x86_64-double" windowsTemplate;
        web-template-nothreads-double-webgpu = mkTemplateRelease "web-template-nothreads-double-webgpu" webTemplateBuild;
        foundationdb-client = fdbClient;

      };

      devShells.${system} = {
        windows = mkShell [ mingw.stdenv.cc ] { };
      };

      checks.${system} = {
        # The engine input must be the pinned commit and the commit its v0.0.0- tag names.
        engine-pin = pkgs.runCommand "engine-pin" { } ''
          if [ "${engine.rev}" != "${engineRev}" ]; then
            echo "error: the engine input is ${engine.rev}, not the pinned commit ${engineRev}" >&2
            exit 1
          fi
          if [ "${engineVersion}" != "${engineTag}" ]; then
            echo "error: the engine input is ${engineVersion}, not the pinned tag ${engineTag}" >&2
            exit 1
          fi
          echo "${engineVersion}" > "$out"
        '';

        # Planted: a template with only WebGL 2, or without godot-sandbox, must be refused; one with every
        # marker must pass.
        web-template-markers =
          pkgs.runCommand "web-template-markers" { nativeBuildInputs = [ pkgs.zip ]; }
            ''
              echo 'canvas.getContext("webgl2")' > godot.js
              echo 'ELFScript' > godot.wasm
              zip -q webgl.zip godot.js godot.wasm
              if ${webTemplateMarkers} webgl.zip; then
                echo "error: a WebGL 2 template passed the WebGPU check" >&2
                exit 1
              fi
              echo 'WebAssembly.Suspending WebAssembly.promising requestAdapter emwgpu' > godot.js
              echo 'no sandbox' > godot.wasm
              zip -q nosandbox.zip godot.js godot.wasm
              if ${webTemplateMarkers} nosandbox.zip; then
                echo "error: a template without godot-sandbox passed the check" >&2
                exit 1
              fi
              echo 'ELFScript' > godot.wasm
              zip -q webgpu.zip godot.js godot.wasm
              ${webTemplateMarkers} webgpu.zip
              touch "$out"
            '';

        # The client version must be a Go pseudo-version of a commit; a tree with changes fails here.
        client-version = pkgs.runCommand "client-version" { } ''
          if ! echo "${clientVersion}" | grep -qxE 'v0\.0\.0-[0-9]{14}-[0-9a-f]{12}'; then
            echo "error: the client version ${clientVersion} is not a Go pseudo-version of a commit" >&2
            exit 1
          fi
          echo "${clientVersion}" > "$out"
        '';
      };

      formatter.${system} = pkgs.nixfmt;
    };
}
