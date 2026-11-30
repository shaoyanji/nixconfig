# The email archive on delphi: NpgsqlRest on loopback, tailnet-only through the
# `tailscale serve` mount in the portal registry. docs/email-archive.md.
{
  self,
  config,
  ...
}: {
  imports = [
    self.modules."services.email-archive"
    # The reading surface: fuzzy search and a relation graph over the same
    # archive, served on loopback and mounted on the tailnet by the portal.
    self.modules."services.mail-atlas"
    # A guest plugin: it declares its own tables, endpoints and routing through
    # services.emailArchive.plugins. modules/plugins/appflow/README.md.
    self.modules."plugins.appflow"
  ];

  services.mailAtlas.enable = true;

  services.emailArchive = {
    enable = true;
    # Off: a Drive token only a browser consent mints, so the mirror ran 55 hourly
    # no-ops reporting success; the bridge carries the tree (docs/email-archive.md).
    gdrive.enable = false;
    # The importer walks the live inbox every hour and hands each new message to
    # the endpoint; 200 new messages a run is a backfill pace, not a limit on the
    # archive (successive runs continue where the previous one stopped).
    importer = {
      enable = true;
      limit = 200;
    };
    sentImporter = {
      enable = true;
      limit = 200;
    };
    # Triage runs after the import. The VIP list is sops
    # (`email-archive.vip-senders`); a new classifier name re-judges the archive,
    # and the newest verdict per message is the one every read uses.
    triage = {
      enable = true;
      # Bumped because the routing changed: a new name re-judges the archive, and
      # the newest verdict per message is the one every read uses. v5 claims the
      # pipeline's own outbound `Application —` copies, Workday acknowledgements
      # and Djinni alerts, which the engine had been leaving in review.
      classifier = "rules+engine+apps+v5";
      # The Gumloop assistant writes one daily digest. It is an agent pointing at
      # what it thinks matters — regular, not bulk — so it stays in front of a
      # person and the feed rule may not close it.
      pointers = ["gumball@gumloop.ai"];
      secondBackend = "openai";
      secondModel = "deepseek/deepseek-v4-flash-0731:free";
      secondFallbackModel = "qwen/qwen3.8-27b:free";
    };
  };

  # No `import.source`: the pipeline is imported on demand while the workflow's
  # JSON is still where new applications appear. Once the database is the source,
  # this stays empty and the timer never exists.
  services.appflowPlugin.enable = true;

  # A question parked for a person is worth a phone: the queue is the durable
  # half, this is the half that arrives. The credentials are the ntfy server's
  # own user (`hosts/delphi/configuration.nix`), decrypted at activation and
  # handed to the unit as a file path.
  services.appflowPlugin.notify = {
    url = "http://127.0.0.1:8096";
    topic = "fleet";
    user = "fleet";
    passwordFile = config.sops.secrets."ntfy/fleet-password".path;
  };
}
