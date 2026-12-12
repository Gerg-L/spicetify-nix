{
  lib,
  stdenv,
  writeText,
  crudini,
  zenity,
}:
lib.makeOverridable (
  {
    spotify,
    spicetify-cli,
    theme,
    config-xpui,
    customColorScheme,
    extensions,
    apps,
    extraCommands,
    wayland,
    colorScheme,
  }:
  let
    inherit (lib) escapeShellArg escapeShellArgs optionalString;
    inherit (stdenv.hostPlatform) isDarwin isLinux;
    resourcesPath =
      if isLinux then
        "share/spotify"
      else if isDarwin then
        "Applications/${spotify.meta.mainDarwinApp or "Spotify.app"}/Contents/Resources"
      else
        throw "The Spicetify builder supports only Linux and Darwin";
    configFile = writeText "spicetify-config-xpui.ini" (lib.generators.toINI { } config-xpui);
    themeDir = "Themes/${theme.name}";
    colorFile = escapeShellArg "${themeDir}/color.ini";
    selectedColorScheme = escapeShellArg config-xpui.Setting.color_scheme;
    additionalCss = theme.additionalCss or "";
    cssFile = writeText "spicetify-additional-CSS" (
      lib.concatLines [
        ""
        additionalCss
      ]
    );
    paletteFile = writeText "spicetify-colors.ini" (
      lib.generators.toINI { } { custom = customColorScheme; }
    );
    copyAssets = lib.concatMapStringsSep "\n    " (args: "cp -ru -- ${escapeShellArgs args}") (
      map (ext: [
        "${ext.src}/${ext.name}"
        "Extensions"
      ]) extensions
      ++ map (app: [
        app.src
        "CustomApps/${app.name}"
      ]) apps
    );
    waylandFlags =
      if wayland then
        "--enable-features=UseOzonePlatform --ozone-platform=wayland --enable-wayland-ime=true"
      else
        "--disable-features=UseOzonePlatform --ozone-platform=x11 --enable-wayland-ime=false";
  in
  spotify.overrideAttrs (
    old:
    (
      {
        name = "spicetify-${theme.name}";
        nativeBuildInputs = (old.nativeBuildInputs or [ ]) ++ [ crudini ];

        postInstall = (old.postInstall or "") + ''

          # Keep the build config, working directory and environment local to Spicetify.
          (
            spicetifyDir=$(mktemp -d "''${NIX_BUILD_TOP}/spicetify.XXXXXXXXXX") || exit 1
            # Copied extensions and apps can contain read-only directories.
            trap '
              find "''${spicetifyDir}" -type d -exec chmod u+rwx {} \;
              rm -rf -- "''${spicetifyDir}"
            ' EXIT
            # Keep cleanup in the outer shell so custom commands can set their own traps.
            (
              cd "''${spicetifyDir}" || exit 1
              export SPICETIFY_CONFIG="''${PWD}"
              export SPICETIFY_STATE="''${PWD}/state"
              mkdir -p "''${SPICETIFY_STATE}" Themes Extensions CustomApps

              cp -r -- ${
                escapeShellArgs [
                  theme.src
                  themeDir
                ]
              }
              chmod -R u+rwX Themes
              ${optionalString (
                additionalCss != ""
              ) "cat ${escapeShellArg cssFile} >>${escapeShellArg "${themeDir}/user.css"}"}
              # These options contain Bash code. Quote it as a single argument to preserve heredocs.
              eval -- ${escapeShellArg (theme.extraCommands or "")}

              ${copyAssets}
              touch ${colorFile}
              ${optionalString (
                customColorScheme != { }
              ) "crudini --merge ${colorFile} <${escapeShellArg paletteFile}"}
              ${optionalString (colorScheme != "") ''
                if ! crudini --get ${colorFile} ${selectedColorScheme} &>/dev/null; then
                  printf 'colorScheme set to non-existent value: %s\n' ${selectedColorScheme} >&2
                  echo "Valid values:" >&2
                  crudini --get ${colorFile} >&2
                  exit 1
                fi
              ''}

              # These paths are only known inside the build.
              touch prefs
              substitute ${escapeShellArg configFile} config-xpui.ini \
                --replace-quiet __SPOTIFY__ "''${out}"/${escapeShellArg resourcesPath} \
                --replace-quiet __PREFS__ "''${SPICETIFY_CONFIG}/prefs"

              eval -- ${escapeShellArg extraCommands}
              ${escapeShellArg (lib.getExe spicetify-cli)} --no-restart backup apply
            )
          )
        '';
      }
      // lib.optionalAttrs (isLinux && wayland != null) {

        fixupPhase = ''
          runHook preFixup

          wrapProgramShell "''${out}/share/spotify/spotify" \
            "''${gappsWrapperArgs[@]}" \
            --prefix LD_LIBRARY_PATH : "''${librarypath}" \
            --prefix PATH : ${escapeShellArg (lib.makeBinPath [ zenity ])} \
            --add-flags ${escapeShellArg waylandFlags}

          runHook postFixup
        '';
      }
    )
  )
)
