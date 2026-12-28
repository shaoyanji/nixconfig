# Home AGENTS.md — one store path per host, no runtime re-parse.
{
  lib,
  inventory,
}: let
  root = ../.;

  badges = {
    active = "🟢 **Active**";
    wip = "🟡 **WIP (not live)**";
    preserved = "⚪ **Preserved (dormant)**";
  };

  preamble = root + "/docs/agent-context/HOME-PREAMBLE.md" |> builtins.readFile;
  workerPreamble = root + "/docs/agent-context/WORKER-PREAMBLE.md" |> builtins.readFile;

  bullets = xs: xs |> lib.concatMapStringsSep "\n" (x: "- ${x}");
  line = label: v: lib.optionalString (v != "" && v != null) "- **${label}**: ${v}\n";

  personaFor = host: let
    hostFile = root + "/modules/user/ai/personas/${host}/AGENTS.md";
    commonFile = root + "/modules/user/ai/hermes-persona/AGENTS.md";
  in
    if hostFile |> builtins.pathExists
    then hostFile |> builtins.readFile
    else if commonFile |> builtins.pathExists
    then commonFile |> builtins.readFile
    else "";

  mkText = host: let
    h = inventory.hosts.${host} or (throw "home-agents: unknown host '${host}'");
    hw = h.hardware or {};
    net = h.network or {};
    p = h.persona or {};
    persona = personaFor host;
    worker = builtins.elem (p.compute_tier or "") ["offload" "sandbox"] || (h.kind or "") == "external";

    hardware =
      line "Model" (hw.model or "")
      + line "CPU" (hw.cpu or "")
      + line "GPU" (hw.gpu or "")
      + line "RAM" (hw.ram or "")
      + line "Storage" (hw.storage_layout or "")
      + line "Display" (hw.display or "")
      + line "Power/Battery" (hw.battery or "")
      + line "Compositor/UI" (
        if (h.desktop_environment or "headless") == "headless"
        then ""
        else h.desktop_environment
      );

    network =
      line "LAN IP" (net.lan_ip or "")
      + line "Tailscale" (
        if (net.tailscale or false)
        then (net.tailscale_hostname or "enabled")
        else ""
      )
      + line "SSH alias" (net.ssh_alias or "")
      + line "Domain" (net.domain or "");

    tasks =
      if (p.allowed_tasks or []) == []
      then "- None defined"
      else p.allowed_tasks |> bullets;

    constraintBullets =
      if (p.constraints or []) == []
      then ""
      else p.constraints |> bullets;

    constraints =
      if constraintBullets == ""
      then ""
      else "\n## Constraints\n\n" + constraintBullets + "\n";

    resourceAlert = lib.optionalString ((p.compute_tier or "") == "strictly-constrained" && constraintBullets != "") ''
      # Host resource alert — read first

      - **RAM**: ${hw.ram or "unknown"}
      ${constraintBullets}

    '';

    taskFile = root + "/taskfiles/${host}.yml";
    taskLines =
      if builtins.pathExists taskFile
      then taskFile |> builtins.readFile |> lib.splitString "\n"
      else [];
    entryPoints =
      lib.range 0 (builtins.length taskLines - 1)
      |> lib.concatMap (i: let
        m = builtins.match "  (${host}:[A-Za-z0-9:_-]+):" (builtins.elemAt taskLines i);
        d =
          if i + 1 < builtins.length taskLines
          then builtins.match "    desc: (.*)" (builtins.elemAt taskLines (i + 1))
          else null;
      in
        lib.optional (m != null) "`task ${builtins.head m}`${lib.optionalString (d != null) " - ${builtins.head d}"}");
    entryPointsText =
      if !worker || entryPoints == []
      then ""
      else "\n## Entry points\n\n" + bullets entryPoints + "\n";

    notHere =
      lib.optional ((h.system_type or "") == "non-nix") "Nix: not installed, so no `nix` commands."
      ++ lib.optional ((h.kind or "") == "external") "Flake management: not flake-managed, so no `nixos-rebuild` or `home-manager switch` target."
      ++ lib.optional (!(net.tailscale or false)) "Tailnet: not joined.";
    notHereText =
      if !worker || notHere == []
      then ""
      else "\n## Not on this host\n\n" + bullets notHere + "\n";

    notes =
      if (h.notes or []) == []
      then ""
      else "\n## Notes\n\n" + (h.notes |> bullets) + "\n";
  in ''
    ${resourceAlert}${
      if worker
      then workerPreamble
      else preamble
    }
    ---

    # Host: ${host} (${badges.${h.status or "preserved"} or (h.status or "unknown")} · `${h.kind or "unknown"}` · `${h.arch or "unknown"}` · `${p.compute_tier or "unclassified"}`)

    > ${p.title or ""} — ${h.role or ""}
    > Directive: ${p.system_prompt_hint or "Operate this host according to AGENTS.md."}

    ## Hardware & Network
    ${hardware}${network}
    ## Allowed Workloads
    ${tasks}
    ${constraints}${entryPointsText}${notHereText}${notes}
    ---

    ${persona}
  '';
in {
  inherit mkText;
}
