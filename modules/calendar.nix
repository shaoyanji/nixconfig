# Google Calendar -> vdirsyncer -> khal, plus the sync service and DMS notifications.
{
  config,
  pkgs,
  lib,
  osConfig ? null,
  ...
}: let
  # A graphical session is a declared capability, not a hostname: the profile
  # that installs the compositor (modules/profiles/base-desktop-environment.nix)
  # sets `programs.niri.enable`. A generation that never imports that profile
  # has no session, so the notifier does not exist there at all — frieren's boot
  # default is headless and gets nothing, while its `desktop` specialisation
  # declares the compositor and gets the unit. Standalone HM hosts have no
  # osConfig, hence no session.
  hasSession =
    pkgs.stdenv.hostPlatform.isLinux
    && osConfig != null
    && (osConfig.programs.niri.enable or false);
  # The OAuth client is declared, not scraped. Both halves come from the sops
  # plane (`googleDrive.clientId` / `.clientSecret` in modules/secrets.yaml,
  # declared in modules/sops.nix), so vdirsyncer reads the rendered secret and no
  # hand-made rclone.conf sits between the config and the credential. rclone keeps
  # its own conf because rclone cannot read sops — the two now merely hold the
  # same client, and the secret plane is the source.
  clientIdPath = config.sops.secrets.gdrive_client_id.path;
  clientSecretPath = config.sops.secrets.gdrive_client_secret.path;

  # The OAuth *token* is the opposite kind of fact: it exists only after an
  # interactive consent flow on that host (calendar skill § First sync), so config
  # cannot declare it. It is the honest runtime condition for sync — and unlike
  # rclone.conf it says what sync actually needs, because a client id with no
  # token still cannot fetch a calendar.
  tokenFile = "${config.xdg.configHome}/vdirsyncer/google_token";

  googleSync = pkgs.writeShellScript "vdirsyncer-google-sync" ''
    for attempt in 1 2; do
      if ${config.services.vdirsyncer.package}/bin/vdirsyncer metasync calendar_google &&
        ${config.services.vdirsyncer.package}/bin/vdirsyncer sync calendar_google; then
        exit 0
      fi
      if [ "$attempt" = 1 ]; then
        ${pkgs.coreutils}/bin/sleep 30
      fi
    done
    exit 1
  '';

  calendarNotify = pkgs.writeShellApplication {
    name = "calendar-notify";
    runtimeInputs = with pkgs; [
      khal
      libnotify
      coreutils
      gnugrep
    ];
    text = ''
      RUNTIME_DIR="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
      STATE_FILE="$RUNTIME_DIR/calendar-notified.cache"
      touch "$STATE_FILE"

      # Look ahead 15 minutes for upcoming events
      # Format: {start-time}|{title}|{location}
      khal list now 15m --format "{start-time}|{title}|{location}" 2>/dev/null | while IFS="|" read -r time title loc; do
        [ -z "$title" ] && continue

        EVENT_KEY="$(date +%Y-%m-%d)-$time-$title"
        if ! grep -qFx "$EVENT_KEY" "$STATE_FILE"; then
          BODY="Starts at $time"
          if [ -n "$loc" ]; then
            BODY="$BODY ($loc)"
          fi

          # Record the event only when the toast was actually delivered: a
          # failed send (no session bus, no notification daemon) must be retried
          # on the next tick, not silently swallowed for the rest of the day.
          if notify-send \
            --app-name="Calendar" \
            --urgency=normal \
            --icon="calendar-symbolic" \
            --category="appointment" \
            "$title" \
            "$BODY"; then
            echo "$EVENT_KEY" >> "$STATE_FILE"
          fi
        fi
      done
    '';
  };
in {
  accounts.calendar.basePath = "${config.xdg.dataHome}/calendars";

  accounts.calendar.accounts."google" = {
    primary = true;
    primaryCollection = "Primary";
    khal = {
      enable = true;
      type = "discover";
    };
    vdirsyncer = {
      enable = true;
      collections = ["from a" "from b"];
      metadata = ["color" "displayname"];
      inherit tokenFile;
      clientIdCommand = ["${pkgs.coreutils}/bin/cat" clientIdPath];
      clientSecretCommand = ["${pkgs.coreutils}/bin/cat" clientSecretPath];
    };
    remote = {
      type = "google_calendar";
    };
    local = {
      type = "filesystem";
      fileExt = ".ics";
    };
  };

  # The self-hosted calendar on delphi (Radicale, module `services.radicale`).
  # Plain CalDAV with the fleet user and a sops password: no OAuth, no consent
  # flow, no token file — which is the whole reason it exists. The collection is
  # seeded by that unit's preStart, so this account finds a calendar rather than
  # an empty principal. Phone clients (DAVx5) use the same URL and user; calendar
  # skill § Radicale.
  # The account is named for the server, not for its one collection. khal names a
  # section after the account and a discovered sub-calendar after its directory,
  # so an account `personal` holding a collection `personal` collides and khal
  # renames the calendar `personal1` — after which `khal -a personal` cannot find
  # it. The Google account shows the shape: section `google`, calendars `Primary`,
  # `Family`, none of them named after the account.
  accounts.calendar.accounts."radicale" = {
    khal = {
      enable = true;
      type = "discover";
    };
    vdirsyncer = {
      enable = true;
      collections = ["from a"];
      metadata = ["displayname"];
    };
    remote = {
      type = "caldav";
      url = "https://delphi.cloudforest-kardashev.ts.net:8457/";
      userName = config.home.username;
      passwordCommand = [
        "${pkgs.coreutils}/bin/cat"
        config.sops.secrets.radicale_password.path
      ];
    };
    local = {
      type = "filesystem";
      fileExt = ".ics";
    };
  };

  programs.khal = {
    enable = true;
    settings = {
      default = {
        default_calendar = "Primary";
      };
    };
    locale = {
      timeformat = "%H:%M";
      dateformat = "%Y-%m-%d";
      longdateformat = "%Y-%m-%d";
      datetimeformat = "%Y-%m-%d %H:%M";
      longdatetimeformat = "%Y-%m-%d %H:%M";
      firstweekday = 0; # Monday
    };
  };

  programs.vdirsyncer = {
    enable = true;
    package = pkgs.vdirsyncer.overridePythonAttrs (old: {
      postPatch =
        (old.postPatch or "")
        + ''
          substituteInPlace vdirsyncer/storage/dav.py \
            --replace-fail 'urlparse.quote(x, "/@")' 'urlparse.quote(x, "/@+")'
        '';
    });
  };

  services.vdirsyncer = {
    enable = pkgs.stdenv.hostPlatform.isLinux;
    package = config.programs.vdirsyncer.package;
    frequency = "*:0/15";
  };

  # Sync runs wherever this host has completed the consent flow: credentials are
  # declared (sops), the token is state, and the condition below is the declarative
  # form of that dependency — no token, no unit, rather than a red one. The pair
  # is retried once, because one flaky collection (a lone 401, a broken pipe) fails
  # the whole oneshot run and skips sync entirely until the next tick.
  systemd.user.services.vdirsyncer = {
    Unit.ConditionPathExists = tokenFile;
    Service.ExecStart = lib.mkForce ["${googleSync}"];
  };

  # Radicale has no consent step, so its sync is its own unit instead of sharing
  # the token gate above: gating both on the Google token would mean a host set up
  # for the self-hosted calendar never syncs until it consents to Google, and
  # dropping the gate would turn "has not consented yet" into a red unit every 15
  # minutes. One unit per credential kind, each conditioned on what it actually
  # needs.
  systemd.user.services.vdirsyncer-personal = {
    Unit = {
      Description = "Sync the self-hosted calendar from Radicale";
      ConditionPathExists = config.sops.secrets.radicale_password.path;
    };
    Service = {
      Type = "oneshot";
      # Two facts decide this line. The pair is `calendar_<account>` —
      # home-manager's naming, not the account's — and a pair is empty until
      # `discover` has run, which declaring the collection does not skip: it
      # answers "Please run `vdirsyncer discover` before synchronization". A unit
      # has no tty, so discover's "create the local collection?" prompt gets EOF
      # and aborts, hence `yes`. No `pipefail` on purpose: once discover stops
      # reading, `yes` dies of SIGPIPE, and that must not be the unit's verdict —
      # sync's status is.
      ExecStart = "${pkgs.bash}/bin/bash -c '${pkgs.coreutils}/bin/yes | ${config.programs.vdirsyncer.package}/bin/vdirsyncer discover calendar_radicale; exec ${config.programs.vdirsyncer.package}/bin/vdirsyncer sync calendar_radicale'";
    };
  };

  systemd.user.timers.vdirsyncer-personal = {
    Unit.Description = "Check the self-hosted calendar every 15 minutes";
    Timer = {
      OnCalendar = "*:0/15";
      Persistent = true;
    };
    Install.WantedBy = ["timers.target"];
  };

  # The notifier only exists on a generation that declares a session, and only
  # runs where the sync that fills khal can work.
  systemd.user.services.calendar-notify = lib.mkIf hasSession {
    Unit = {
      Description = "Google Calendar event notifier via libnotify/dms";
      After = ["graphical-session.target"];
      ConditionPathExists = tokenFile;
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${calendarNotify}/bin/calendar-notify";
    };
  };

  systemd.user.timers.calendar-notify = lib.mkIf hasSession {
    Unit = {
      Description = "Check for upcoming calendar events every 5 minutes";
    };
    Timer = {
      OnCalendar = "*:0/5";
      Persistent = true;
    };
    Install = {
      WantedBy = ["timers.target"];
    };
  };
}
