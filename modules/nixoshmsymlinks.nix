# Out-of-store home symlinks, so editors and Obsidian see the NAS copies of notes and projects.
{
  lib,
  pkgs,
  config,
  osConfig ? {},
  fleetHost ? (osConfig.networking.hostName or (config.networking.hostName or "")),
  ...
}: let
  nixNAS = "/Volumes/data";
  hostName = fleetHost;
  invHost =
    if hostName != ""
    then (osConfig.fleet.inventory.hosts.${hostName} or (config.fleet.inventory.hosts.${hostName} or null))
    else null;
  # A cloud host has no NAS to link into, so it must not inherit /Volumes/data
  # symlinks that resolve to nothing. That is the declared category, not a name list.
  hasNas = (invHost.category or "") != "cloud";
  cfg = config.nixoshmsymlinks;
  nasLinks = {
    "vaults/personal" = "${nixNAS}/Obsidian-Git-Sync";
    "vaults/work" = "${nixNAS}/work";
    "Documents/nixconfig" = "${nixNAS}/nixconfig";
    "Documents/jobby" = "${nixNAS}/jobby";
    "Documents/docs" = "${nixNAS}/documents";
    "Documents/books" = "${nixNAS}/books";
    "Downloads/downloads" = "${nixNAS}/downloads";
    "Downloads/storage" = "${nixNAS}/storage";
    "Applications/appimages" = "${nixNAS}/appimages";
    "Music/muzik" = "${nixNAS}/music";
    "Pictures/pictures" = "${nixNAS}/pics";
    "Videos/videos" = "${nixNAS}/video";
    "Libation/Books" = "${nixNAS}/audiobooks/Books";
    ".ollama/models" = "${nixNAS}/ollama";
  };
in {
  options.nixoshmsymlinks = {
    enable =
      lib.mkEnableOption "NAS-backed home directory symlinks"
      // {
        default = hasNas;
      };
  };

  config = lib.mkIf cfg.enable {
    home = {
      packages = [];
      activation.nixNasSymlinks = lib.hm.dag.entryAfter ["linkGeneration"] (
        lib.concatStringsSep "\n" (lib.mapAttrsToList (rel: target: ''
            run mkdir -p "$HOME/${builtins.dirOf rel}"
            run ln -sfn "${target}" "$HOME/${rel}"
          '')
          nasLinks)
      );
      sessionPath =
        lib.optionals pkgs.stdenv.hostPlatform.isAarch64 [
        ]
        ++ lib.optionals pkgs.stdenv.hostPlatform.isx86_64 [
          # "${nixNAS}/bin-x86"
        ];
      sessionVariables = {};
    };
  };
}
