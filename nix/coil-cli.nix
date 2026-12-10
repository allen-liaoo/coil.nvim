# The `coil` command (../bin/coil), running a given Neovim instead of the `nvim` on PATH. The
# standalone `coil` (./coil-standalone.nix) and nixvim's `plugins.coil.cli.package` (./nixvim.nix)
# are built with it.
#
#   pkgs.callPackage ./nix/coil-cli.nix { nvim = <a Neovim with coil.nvim and oil.nvim>; }
#
# `appname`, if given, is the NVIM_APPNAME that Neovim runs as (COIL_APPNAME in ../bin/coil).
{
  lib,
  runCommandLocal,
  runtimeShell,
  makeWrapper,
  nvim ? throw "coil-cli runs a Neovim you give it: coil-cli.override { nvim = <your Neovim>; } (coil-filechooser runs coil-cli)", # required
  appname ? null,
}:
# Only coil's command and its desktop entry: a Neovim's own bin/nvim and share/ would collide with
# the user's Neovim when installed into the same profile
let
  version = lib.fileContents ../VERSION;
in
runCommandLocal "coil-${version}"
  {
    nativeBuildInputs = [ makeWrapper ];
    passthru = {
      inherit nvim version;
    };
    meta = {
      description = "Terminal file manager built on Neovim, oil.nvim and coil.nvim";
      homepage = "https://github.com/allen-liaoo/coil.nvim";
      license = lib.licenses.mit;
      # A bash script. (nixvim's Neovim has no platforms of its own.)
      platforms = lib.platforms.unix;
      mainProgram = "coil";
    };
  }
  ''
    mkdir -p $out/bin
    substitute ${../bin/coil} $out/bin/coil \
      --replace-fail '#!/usr/bin/env bash' '#!${runtimeShell}' \
      --replace-fail 'version=0-unstable' 'version=${version}'
    chmod +x $out/bin/coil
    wrapProgram $out/bin/coil \
      --set COIL_NVIM '${lib.getExe nvim}' ${
        lib.optionalString (appname != null) "--set COIL_APPNAME ${lib.escapeShellArg appname}"
      }
    # Its desktop entry, so desktops can list coil and open directories with it
    install -Dm444 ${../assets/coil.desktop} $out/share/applications/coil.desktop
  ''
