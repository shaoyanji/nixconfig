# flake/policies.nix — the rules the docs state, as predicates over the tree.
# Cite one as [[flake/policies.nix#id]] instead of restating it: flake/policies.nix#rules-are-cited-not-restated
{
  lib,
  nixComments ? null,
}: let
  root = ../.;
  keyOf = p:
    if builtins.isPath p || (toString p |> lib.hasPrefix "/")
    then rel p
    else toString p;
  fileTexts =
    builtins.listToAttrs
    <| map (f: {
      name = rel f;
      value = builtins.readFile f;
    })
    treeFiles;
  fileLines = builtins.mapAttrs (_: text: text |> lib.splitString "\n") fileTexts;
  read = p:
    fileTexts.${
      keyOf p
    } or (
      if builtins.isPath p || (toString p |> lib.hasPrefix "/")
      then builtins.readFile p
      else root + "/${p}" |> builtins.readFile
    );
  linesOf = p: fileLines.${keyOf p} or (p |> read |> lib.splitString "\n");
  # `.*` in builtins.match recurses per byte: splitString, not lib.hasInfix — scripts/task/image-daily.sh
  hasInfix = infix: content:
    infix == "" || (content |> lib.splitString infix |> builtins.length) > 1;
  has = p: needle: p |> read |> hasInfix needle;
  anyLine = p: pred: p |> linesOf |> lib.any pred;
  # Text form, for the probes a fixture drives on content that is not a tree file.
  anyLineOf = text: pred: text |> lib.splitString "\n" |> lib.any pred;

  # The comment census (lib/nix-comments.nix). `flake/outputs.nix` passes it in so
  # the 316-file walk happens once; a standalone importer (the site render) gets
  # its own copy rather than a second definition.
  nixCommentsCtl =
    if nixComments != null
    then nixComments
    else
      import ./nix-comments.nix {
        inherit lib;
        inherit ((import ../lib/nix-files.nix {inherit lib;})) paths;
      };

  # Top-level files of one directory with a suffix. No tree walk: walking the
  # root would copy the repository into the store just to list markdown.
  filesWithSuffix = dir: suffix:
    root
    + "/${dir}"
    |> builtins.readDir
    |> lib.filterAttrs (n: t: t == "regular" && lib.hasSuffix suffix n)
    |> builtins.attrNames
    |> map (n:
      if dir == "."
      then n
      else "${dir}/${n}");

  taskfiles = filesWithSuffix "taskfiles" ".yml";
  shellScripts = filesWithSuffix "scripts/task" ".sh";

  # Every .nix under a directory, repo-relative. The systemd policies read the
  # modules that DECLARE units, which is a directory walk, not a top-level list;
  # `tests/policies/run.sh` points the walk at a past tree, so it takes one.
  nixUnderIn = tree: dir: let
    walk = d: let
      entries = tree + "/${d}" |> builtins.readDir;
    in
      entries
      |> builtins.attrNames
      |> lib.concatMap (n: let
        rel =
          if d == "."
          then n
          else "${d}/${n}";
      in
        if entries.${n} == "directory"
        then walk rel
        else lib.optional (lib.hasSuffix ".nix" n) rel);
  in
    walk dir;
  nixUnder = nixUnderIn root;

  # `systemd.services.<name> = …` blocks: from a declaration line to the next one,
  # so a `Restart` cannot borrow a neighbouring unit's classification.
  # A unit's attrset extent: from its declaration through the first following non-comment line
  # indented no deeper than the declaration itself. Indentation, not "next declaration", because a
  # partial override (`systemd.services.<n>.serviceConfig = …`) and a block with no sibling after it
  # both otherwise swallow unrelated lines and report a `Restart` belonging to another unit — a
  # false positive, which is worse than no gate.
  # --- library reads: the gate behind #library-content-is-not-scheduled ------
  # A library on a network mount is metadata to anything automatic. Deleting the
  # offender is not the gate; this predicate is.
  # Rule: [[flake/policies.nix#library-content-is-not-scheduled]], cited in AGENTS.md.
  netMounts = ["/Volumes/data" "/mnt/burgernas"];
  contentExtractors = ["unsquashfs" "readelf"];
  unitHosts = nixUnder "modules" ++ nixUnder "hosts";
  libraryExtractors =
    shellScripts
    ++ unitHosts
    |> builtins.filter (p: let
      t = read p;
    in
      (netMounts |> lib.any (m: hasInfix m t))
      && (contentExtractors |> lib.any (r: hasInfix r t)));
  extractorNames = libraryExtractors |> map (p: p |> builtins.baseNameOf |> lib.removeSuffix ".sh");
  # The unit's own file never contains the extractor — it names the script — so
  # this is a name match against the scripts that do.
  scheduledLibraryExtractions =
    unitHosts
    |> builtins.filter (p: let
      t = read p;
    in
      (t |> hasInfix "systemd.")
      && (extractorNames |> lib.any (n: hasInfix n t)));
  # flake/policies.nix#library-content-is-not-scheduled
  libraryPathWatchers =
    unitHosts
    |> builtins.filter (p: let
      t = read p;
    in
      (netMounts |> lib.any (m: hasInfix m t))
      && ((t |> hasInfix "systemd.paths") || (t |> hasInfix "systemd.user.paths")));
  # Named explicitly so a revert cannot pass by having no unit at all.
  deletedLibraryIntegrators = builtins.filter (p: root + "/${p}" |> builtins.pathExists) [
    "scripts/task/appimage-integrate.sh"
    "modules/scripts/appimage-integrate.nix"
    "modules/user/desktop/appimage-launchers.nix"
  ];

  indentOf = l: l |> builtins.match "([[:space:]]*).*" |> builtins.head |> builtins.stringLength;
  serviceBlocks = p: let
    lines = p |> linesOf;
    isStart = l: l |> builtins.match "[[:space:]]*systemd\\.services\\.[A-Za-z0-9_.-]+ *=.*" |> (m: m != null);
    isComment = l: l |> builtins.match "[[:space:]]*#.*" |> (m: m != null);
    isBlank = l: l |> builtins.match "[[:space:]]*" |> (m: m != null);
    indices = lib.range 0 ((lines |> builtins.length) - 1);
    starts = indices |> builtins.filter (i: isStart (builtins.elemAt lines i));
    endOf = i: let
      at = builtins.elemAt lines i;
      sibling =
        indices
        |> builtins.filter (
          j: j > i && !(isBlank (builtins.elemAt lines j)) && !(isComment (builtins.elemAt lines j)) && indentOf (builtins.elemAt lines j) <= indentOf at
        );
    in
      if sibling == []
      then lines |> builtins.length
      else (sibling |> builtins.head) + 1;
  in
    if lines == []
    then []
    else starts |> map (i: lines |> lib.sublist i (endOf i - i) |> lib.concatStringsSep "\n");

  # flake/policies.nix#systemd-units-are-capability-gated
  unitModules =
    nixUnder "modules"
    |> builtins.filter (
      p:
        (p |> read |> hasInfix "systemd.services")
        || (p |> read |> hasInfix "systemd.user.services")
    );
  # Every module, not only unit declarations: flake/policies.nix#capabilities-are-traits-not-names
  hostnameGateLine = l:
    (l |> builtins.match ".*builtins\\.elem hostName.*" |> (m: m != null))
    || (l |> builtins.match ".*lib\\.elem hostName.*" |> (m: m != null))
    || (l |> builtins.match ".*hostName ==.*" |> (m: m != null))
    # `hostName != "frieren"` is the same list in the negative: a capability
    # nobody declared. The empty-string guard (`hostName != ""`, used to pick an
    # inventory entry) is not a hostname comparison and stays legal.
    || (l |> builtins.match ".*hostName *[!=]= *\"[^\"]+\".*" |> (m: m != null));
  hostnameGatedIn = tree:
    nixUnderIn tree "modules"
    |> builtins.filter (p: anyLineOf (tree + "/${p}" |> builtins.readFile) hostnameGateLine);
  hostnameGatedModules = hostnameGatedIn root;
  hostnameGatedUnitModules = hostnameGatedModules |> builtins.filter (p: unitModules |> builtins.elem p);
  unclassifiedDaemons =
    nixUnder "modules"
    ++ nixUnder "hosts"
    |> builtins.filter (p: root + "/${p}" |> builtins.pathExists)
    |> lib.concatMap (
      p:
        p
        |> serviceBlocks
        |> builtins.filter (b: (b |> hasInfix "Restart") && !(b |> hasInfix "X-Fleet-Role"))
        |> map (b: "${p}: ${b |> lib.splitString "\n" |> builtins.head |> lib.removeSuffix "\n"}")
    );

  # The normative documents: the ones allowed to state a rule. Skills are
  # procedure, deliberately out of scope (`.agents/SCHEMA.md` §4).
  normativeDocs = builtins.filter (d: root + "/${d}" |> builtins.pathExists) [
    "AGENTS.md"
    "README.md"
    "MANUAL.md"
    ".agents/SCHEMA.md"
    ".agents/README.md"
    "docs/agent-contract.md"
    "docs/ci-pipeline.md"
    "docs/issue-classes.md"
    "docs/nix-patterns.md"
    "docs/sops-rekey.md"
    "docs/storage-taxonomy.md"
    "taskfiles/README.md"
  ];

  # POSIX ERE, not PCRE: a literal `[` is `[[]`, so `[[` is `[[][[]`. An
  # anchored group is the only capture, which `builtins.split` requires.
  citationRe = "[[][[]flake.policies.nix#([A-Za-z0-9_-]+)]]";

  citations =
    (
      normativeDocs
      |> lib.concatMap (doc: let
        groups = doc |> read |> builtins.split citationRe |> builtins.filter builtins.isList;
      in
        groups
        |> map (g: {
          inherit doc;
          id = g |> builtins.head;
        }))
    )
    # A `.nix` comment cites a rule the same way a page does, without the brackets:
    # one citation set, so a comment cannot name a policy that was renamed.
    ++ (
      nixCommentsCtl.policyCites
      |> map (r: {
        doc = "${r.file}:${toString r.line}";
        inherit (r) id;
      })
    );

  # A root markdown file is either one of the living documents or a pointer
  # stub. Anything else is a new document that belongs in `docs/`.
  knownRootMd = [
    "AGENTS.md"
    "ARCHITECTURE.md"
    "EXPERIMENTS.md"
    "HANDOFF.md"
    "MANUAL.md"
    "README.md"
    "TODO.md"
  ];
  rootMd = filesWithSuffix "." ".md";
  strayRootMd = rootMd |> builtins.filter (f: !(knownRootMd |> builtins.elem f));

  rel = p: p |> toString |> lib.removePrefix "${toString root}/";

  # Position, not presence: a guard that runs after the expensive step is
  # decoration. An absent needle resolves to the whole file, so `before` is false
  # for a guard somebody deleted.
  offsetOf = p: needle: p |> read |> lib.splitString needle |> builtins.head |> builtins.stringLength;
  before = p: a: b:
    offsetOf p a
    < offsetOf p b
    && offsetOf p a < (p |> read |> builtins.stringLength);
  anyMatchingLine = p: re: p |> linesOf |> lib.any (l: l |> builtins.match re |> (m: m != null));

  # --- secrets: encrypted per VALUE, not per file ---------------------------
  # Position is the rule: flake/policies.nix#secrets-are-encrypted
  indexOf = pred: xs: let
    go = i: rest:
      if rest == []
      then xs |> builtins.length
      else if rest |> builtins.head |> pred
      then i
      else go (i + 1) (builtins.tail rest);
  in
    go 0 xs;

  plaintextValues = file: let
    lines = file |> linesOf;
    cut = lines |> indexOf (l: lib.hasPrefix "sops:" l);
    body = lines |> lib.take cut;
    meta = lines |> lib.drop cut;
    suffixHit = meta |> lib.findFirst (l: l |> lib.trim |> lib.hasPrefix "unencrypted_suffix:") null;
    suffix =
      if suffixHit == null
      then null
      else suffixHit |> lib.trim |> lib.removePrefix "unencrypted_suffix:" |> lib.trim; # Return the KEY, never the value: a gate error must not echo a secret.
    plainKey = l: let
      t = l |> lib.trim;
      m = t |> builtins.match "([A-Za-z0-9_.-]+):[[:space:]]+(.+)";
    in
      if t == "" || lib.hasPrefix "#" t || m == null
      then null
      else
        (
          let
            key = builtins.head m;
            value = lib.trim (builtins.elemAt m 1);
          in
            if !(value |> lib.hasPrefix "ENC[") && !(suffix != null && lib.hasSuffix suffix key)
            then key
            else null
        );
  in
    body |> map plainKey |> builtins.filter (k: k != null);

  # The library's release table, read as data: a row that lands in an arch dir
  # without a pin downloads whichever asset eget feels like.
  library = import (root + "/tools/library.nix");
  unpinnedRows =
    library.tools
    |> builtins.attrNames
    |> lib.concatMap (
      name: let
        t = library.tools.${name};
        archDirs = t.dirs |> builtins.filter (d: d != "appimages");
        missing = archDirs |> builtins.filter (d: !(t ? pick) || !(t.pick |> builtins.hasAttr d));
      in
        missing |> map (d: "${name}/${d}")
    );

  # --- exposure: the general gates that retire the rotation chore -------------
  # A secret MOVES; each move has a gate:
  # credentials: flake/policies.nix#credentials-never-land-in-a-tracked-file
  # eval decrypt: flake/policies.nix#secrets-are-not-decrypted-at-eval
  # printing diff: flake/policies.nix#decrypted-documents-are-compared-not-printed
  # unregistered file: flake/policies.nix#secrets-files-are-registered
  secretsMirror = "modules/secrets.yaml";
  secretsSubmodule = "modules/secrets/secrets.yaml";
  secretsDir = "modules/secrets";
  sopsFiles = [
    "modules/secrets.yaml"
    "modules/ssh-ca-key.yaml"
    "modules/secrets/apikeys.yaml"
    "modules/secrets/DE-Taskfile.yaml"
    "modules/secrets/fullsecrets.yaml"
    "modules/secrets/pii.yaml"
    "modules/secrets/secrets.yaml"
  ];
  # Completeness is the rule: flake/policies.nix#secrets-files-are-registered
  encryptedInSecretsDir =
    if root + "/${secretsDir}" |> builtins.pathExists
    then
      root
      + "/${secretsDir}"
      |> builtins.readDir
      |> lib.filterAttrs (n: t: t == "regular" && !(lib.hasPrefix "." n) && lib.hasSuffix ".yaml" n)
      |> builtins.attrNames
      |> map (n: "${secretsDir}/${n}")
    else [];
  unregisteredSops = encryptedInSecretsDir |> builtins.filter (f: !(sopsFiles |> builtins.elem f));
  # A clone without the submodule checked out must still evaluate: the files that
  # are here are scanned, the ones that are not are reported by the registry gate
  # the moment they appear.
  presentSopsFiles = sopsFiles |> builtins.filter (f: root + "/${f}" |> builtins.pathExists);
  # A bare tree has no submodule, so a library read works on one machine only.
  # Match the directory with its slash: `modules/secrets.yaml` is the mirror.
  secretsReads = nixUnder "lib" |> builtins.filter (p: p |> read |> hasInfix "modules/secrets/");

  # --- one spelling for where a secrets file lives ---------------------------
  # flake/policies.nix#secrets-path-is-resolved-in-one-place
  secretsPathHelper = "scripts/task/lib/paths.sh";
  # Naming the path IS these files' job: the drift gate compares the two copies,
  # and the openwrt wrapper resolves one in a store context where the submodule
  # may not be checked out at all.
  secretsPathExempt = [
    secretsPathHelper
    "scripts/task/sops-drift-check.sh"
    "scripts/openwrt/openwrt.sh"
  ];
  scriptFiles = let
    walk = d: let
      entries = root + "/${d}" |> builtins.readDir;
    in
      entries
      |> builtins.attrNames
      |> lib.concatMap (n: let
        rel =
          if d == "."
          then n
          else "${d}/${n}";
      in
        if entries.${n} == "directory"
        then walk rel
        else lib.optional (lib.hasSuffix ".sh" n || lib.hasSuffix ".py" n) rel);
  in
    if root + "/scripts" |> builtins.pathExists
    then walk "scripts"
    else [];
  # Only the code before `#` counts, as in the eval-decrypt gate. Python has no
  # comment convention, so there only a quoted literal or an `os.path.join` counts.
  spellsSecretsPath = p:
    (p |> read |> hasInfix "modules/secrets")
    && (
      if lib.hasSuffix ".py" p
      then
        anyLine p (l:
          ((l |> hasInfix "os.path.join") && (l |> hasInfix "modules/secrets"))
          || (l |> builtins.match ".*[\"']modules/secrets[/.].*" |> (m: m != null)))
      else
        anyLine p (l: let
          code = codePart l;
        in
          (code |> hasInfix "modules/secrets.yaml")
          || (code |> builtins.match ".*modules/secrets/[A-Za-z0-9_.-]+\\.yaml.*" |> (m: m != null)))
    );
  secretsPathOffenders =
    scriptFiles |> builtins.filter (p: !(secretsPathExempt |> builtins.elem p) && spellsSecretsPath p);
  # The task plane spells it `{{.SECRETS}}`, fed from the same helper: only code
  # before `#` that invokes sops counts, so a `desc:` cannot trip the gate.
  taskfilePlane = ["Taskfile.yml"] ++ taskfiles |> builtins.filter (p: root + "/${p}" |> builtins.pathExists);
  spellsSecretsInTask = p:
    anyLine p (l: let
      code = codePart l;
    in
      (code |> hasInfix "sops")
      && !(code |> hasInfix "{{.SECRETS}}")
      && (
        (code |> hasInfix "modules/secrets.yaml")
        || (code |> builtins.match ".*modules/secrets/[A-Za-z0-9_.-]+\\.yaml.*" |> (m: m != null))
      ));
  taskfileOffenders = taskfilePlane |> builtins.filter spellsSecretsInTask;
  # The positive half — source the resolver, take the location from it:
  # flake/policies.nix#secrets-path-is-resolved-in-one-place
  secretsAccessors = ["secret_get" "secret_file" "apikeys_file" "pii_file" "secrets_dir"];
  readsSecrets = text:
    ((text |> hasInfix "sops") || (secretsAccessors |> lib.any (a: text |> hasInfix a)))
    && anyLineOf text (l: let
      code = codePart l;
    in
      (code |> builtins.match ".*sops[[:space:]]+(-d|--decrypt)([[:space:]].*)?" |> (m: m != null))
      || (secretsAccessors |> lib.any (a: code |> hasInfix a)));
  sourcesResolver = text:
    ((text |> hasInfix "paths.sh") || (text |> hasInfix "PATHS_HELPER"))
    && anyLineOf text (l: let
      code = codePart l;
    in
      (code |> builtins.match "[[:space:]]*(\\.|source)[[:space:]]+.*paths\\.sh.*" |> (m: m != null))
      || (code |> hasInfix "PATHS_HELPER"));
  # These receive a file instead of resolving one: `secretsPathExempt` above, the
  # decrypt/edit/push helpers (the task plane expands the path), and the media relay.
  secretsReaderExempt =
    secretsPathExempt
    ++ [
      "scripts/task/sops-decrypt-to.sh"
      "scripts/task/sops-edit-commit.sh"
      "scripts/task/secrets-push.sh"
      "scripts/media-relay/r2-env.sh"
    ];
  # Name and text, so the gate reads tree files and the fixture reads history
  # through one implementation.
  secretsScriptProblems = name: text:
    lib.optional (readsSecrets text && !(sourcesResolver text) && !(secretsReaderExempt |> builtins.elem name))
    "reads secrets without the resolver — source the shared paths helper and take the location from secret_get";
  secretsResolverOffenders = scriptFiles |> builtins.filter (p: secretsScriptProblems p (read p) != []);

  # The build command is read off the QUOTED attribute it builds: the flags in
  # front of it (`-L`, `--option … "$keys"`) are not part of the rule and neither
  # is their order. Matching the whole command failed a correct prefix
  # (2026-11-17); matching the flag anywhere in the file passed a build that never
  # repeated the key set (the 2722-path rebuild, 2026-11-02).
  buildAnchor = "#\${attr}\"";
  ciKeyProblems = text: let
    lines = text |> lib.splitString "\n";
    count = needle: lines |> lib.count (l: l |> hasInfix needle);
    builds = lines |> builtins.filter (l: l |> hasInfix buildAnchor);
    keyed = l: (l |> hasInfix "--option trusted-public-keys") && (l |> hasInfix "\"$keys\"");
  in
    lib.optional (count "substituters =" != count "trusted-public-keys =")
    "a substituters line has no matching trusted-public-keys line"
    ++ lib.optional (count "trusted-public-keys =" < 1) "no trusted-public-keys line"
    ++ lib.optional (!(text |> hasInfix "niks3.numtide.com-1:")) "the numtide signature is not among the keys"
    ++ lib.optional (builds == []) "no command builds the quoted attribute"
    ++ lib.optional (builds != [] && !(builds |> lib.all keyed))
    "the command that builds the quoted attribute does not repeat the key set"
    ++ lib.optional (
      builds
      != []
      && lib.any (l: (l |> hasInfix "--option trusted-public-keys") && !(l |> hasInfix buildAnchor)) lines
    )
    "the key set is repeated on a command that does not build the quoted attribute";
  plaintextSecrets = presentSopsFiles |> lib.concatMap (f: f |> plaintextValues |> map (l: "${f}: ${l}"));
  # `task infra:secrets:sync` copies it; identity is the invariant.
  # flake/policies.nix#secrets-mirror-is-a-copy
  mirrorDrift =
    (root + "/${secretsMirror}" |> builtins.pathExists)
    && (root + "/${secretsSubmodule}" |> builtins.pathExists)
    && read secretsMirror != read secretsSubmodule;

  # Positions only: a gate failure is printed into a transcript.
  hitsWhere = p: pred: let
    lines = p |> linesOf;
    idx = lib.range 0 ((lines |> builtins.length) - 1) |> builtins.filter (i: pred (builtins.elemAt lines i));
  in
    idx |> map (i: "${p}:${toString (i + 1)}");

  # Prefixes cannot be values: flake/policies.nix#credentials-never-land-in-a-tracked-file
  textSuffixes = [".md" ".nix" ".sh" ".yml" ".yaml" ".toml" ".json"];
  credentialShapes = [
    "ghp_[A-Za-z0-9]{30,}"
    "github_pat_[A-Za-z0-9_]{20,}"
    "AKIA[0-9A-Z]{16}"
    "-----BEGIN [A-Z ]*PRIVATE KEY-----"
    "sk-[A-Za-z0-9_-]{20,}"
    "xox[baprs]-[A-Za-z0-9-]{10,}"
    "AIza[0-9A-Za-z_-]{35}"
    "nvapi-[A-Za-z0-9_-]{20,}"
    "gsk_[A-Za-z0-9]{30,}"
  ];
  # Every tracked text file; `.git` and `node_modules` are skipped explicitly, so a
  # dirty tree cannot make the walk read a vendored tree.
  textFiles = let
    walk = d: let
      entries = root + "/${d}" |> builtins.readDir;
      rel = n:
        if d == "."
        then n
        else "${d}/${n}";
      step = n: let
        r = rel n;
      in
        if entries.${n} == "directory"
        then
          if n == ".git" || n == "node_modules"
          then []
          else walk r
        else lib.optional (textSuffixes |> lib.any (s: lib.hasSuffix s n)) r;
    in
      entries |> builtins.attrNames |> lib.concatMap step;
  in
    walk ".";
  # `tests/` is exempt: a fixture has to contain the shape it asserts on — the
  # same reason `scripts/task/host-paths-check.sh` skips it — and its material is
  # fake by construction. Every other tracked text file is still read.
  credentialRe = "(${credentialShapes |> lib.concatStringsSep "|"})";
  fixedCredentialMarkers = ["ghp_" "github_pat_" "AKIA" "-----BEGIN " "xox" "AIza" "nvapi-" "gsk_"];
  skCredentialShape = text:
    text
    |> lib.splitString "sk-"
    |> builtins.tail
    |> lib.any (part: part |> builtins.match "^[A-Za-z0-9_-]{20,}.*" |> (m: m != null));
  mayContainCredential = text:
    (fixedCredentialMarkers |> lib.any (needle: text |> hasInfix needle))
    || skCredentialShape text;
  credentialHits =
    textFiles
    |> builtins.filter (p: !(p |> lib.hasPrefix "tests/"))
    |> builtins.filter (p: p |> read |> mayContainCredential)
    |> builtins.filter (p: p |> read |> builtins.split credentialRe |> builtins.length |> (n: n > 1))
    |> lib.concatMap (
      p: hitsWhere p (l: l |> builtins.match ".*${credentialRe}.*" |> (m: m != null))
    );

  # /nix/store is world-readable: flake/policies.nix#secrets-are-not-decrypted-at-eval
  # The registry itself is excepted: stating this rule means naming the idiom.
  nixSources =
    nixUnder "modules"
    ++ nixUnder "hosts"
    ++ nixUnder "flake"
    ++ nixUnder "lib"
    |> builtins.filter (
      p: p != "flake/policies.nix"
    );
  # A trailing comment that mentions the idiom is not the idiom.
  codePart = l: l |> lib.splitString "#" |> builtins.head;
  decryptAtEval =
    nixSources
    |> lib.concatMap (
      p: hitsWhere p (l: l |> codePart |> hasInfix "sops -d")
    );

  # `cmp -s` answers the question and prints nothing: flake/policies.nix#decrypted-documents-are-compared-not-printed
  printedDiff =
    shellScripts
    ++ taskfiles
    |> lib.concatMap (
      p:
        hitsWhere p (
          l:
            (l |> hasInfix "sops -d")
            && ((l |> hasInfix "| diff") || (l |> hasInfix "diff -") || (l |> hasInfix "diff <("))
        )
    );

  # --- user access: one source of keys, no host-local key literals ----------
  # The break-glass list is the one exception: flake/policies.nix#ca-only-user-access
  keySourceFiles = [
    "modules/config/authorized-keys.nix"
    "modules/ssh-ca.nix"
    "modules/profiles/nixbuild-client.nix"
  ];
  outOfScopeHosts = [
    "hosts/netbook/"
    "hosts/microvms/"
  ];
  ownKeyLiterals =
    nixFiles
    |> builtins.filter (
      p: let
        r = rel p;
      in
        !(keySourceFiles |> builtins.elem r)
        && !(outOfScopeHosts |> lib.any (h: lib.hasPrefix h r))
        && anyMatchingLine p ".*(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp256) AAAA.*"
    );

  # Agent-facing prose is a cost, not an aesthetic: flake/policies.nix#agent-prose-budget
  # Unbudgeted skill markdown: flake/policies.nix#skill-references-bounded
  skillExtraMd =
    treeFiles
    |> builtins.filter (p: let
      r = rel p;
    in
      lib.hasPrefix ".agents/skills/" r
      && lib.hasSuffix ".md" r
      && !(lib.hasSuffix "/SKILL.md" r));
  skillExtraViolations =
    skillExtraMd
    |> builtins.filter (p: let
      r = rel p;
    in
      !(hasInfix "/references/" r) || lineCount p > 100)
    |> map (p: "${rel p} (${toString (lineCount p)} lines)");

  # Duplicate skill dirs across .agents/skills and modules/user/ai/skills: flake/policies.nix#no-duplicate-skills
  agentSkillDirs =
    root
    + "/.agents/skills"
    |> builtins.readDir
    |> lib.filterAttrs (_: t: t == "directory")
    |> builtins.attrNames;
  runtimeSkillDirs =
    root
    + "/modules/user/ai/skills"
    |> builtins.readDir
    |> lib.filterAttrs (_: t: t == "directory")
    |> builtins.attrNames;
  duplicateSkillDirs = agentSkillDirs |> builtins.filter (n: runtimeSkillDirs |> builtins.elem n);
  allSkillDirs = lib.unique <| agentSkillDirs ++ runtimeSkillDirs;

  # No broken .agents/skills/<name> citations outside history/notes/turns: flake/policies.nix#no-broken-skill-refs
  skillRefScanExts = [".nix" ".md" ".yml" ".yaml" ".sh" ".py" ".tsv"];
  skillRefMatches = p: let
    txt = builtins.readFile p;
    parts = builtins.split "\\.agents/skills/([A-Za-z0-9][A-Za-z0-9_-]*)" txt;
    names =
      parts
      |> builtins.filter builtins.isList
      |> map builtins.head
      |> lib.unique;
  in
    names |> builtins.filter (n: !(builtins.elem n allSkillDirs));
  brokenSkillRefs =
    treeFiles
    |> builtins.filter (p: let
      r = rel p;
    in
      (skillRefScanExts |> lib.any (ext: lib.hasSuffix ext r))
      && !(lib.hasPrefix "docs/history/" r)
      && !(lib.hasPrefix "lib/agent-turns/" r)
      && r != "AGENTS.nix"
      && r != "flake/policies.nix")
    |> lib.concatMap (p:
      map (n: "${rel p} -> .agents/skills/${n}") (skillRefMatches p));

  # No handoff/todo/experiments markdown under hosts/: flake/policies.nix#no-host-handoff-md
  hostDisallowedNames = ["HANDOFF.md" "TODO.md" "EXPERIMENTS.md"];
  hostHandoffMd =
    treeFiles
    |> builtins.filter (p: let
      r = rel p;
    in
      lib.hasPrefix "hosts/" r && (hostDisallowedNames |> builtins.elem (builtins.baseNameOf r)))
    |> map rel;

  # No duplicate living doc basenames outside docs/history/: flake/policies.nix#no-duplicate-doc-names
  sharedDocNames = ["README.md" "SKILL.md" "DESIGN.md" "SOUL.md" "AGENTS.md" "MANUAL.md"];
  livingMd =
    treeFiles
    |> builtins.filter (p: let
      r = rel p;
    in
      lib.hasSuffix ".md" r
      && !(lib.hasPrefix "docs/history/" r)
      && !(sharedDocNames |> builtins.elem (builtins.baseNameOf r)))
    |> map rel;
  livingByBase =
    livingMd
    |> lib.foldl' (acc: r: let
      b = builtins.baseNameOf r;
    in
      acc // {"${b}" = (acc."${b}" or []) ++ [r];}) {};
  duplicateDocNames =
    livingByBase
    |> lib.filterAttrs (_: ps: builtins.length ps > 1)
    |> lib.mapAttrsToList (b: ps: "${b}: ${ps |> lib.concatStringsSep ", "}");

  lineCount = p: (p |> builtins.readFile |> lib.splitString "\n" |> builtins.length) - 1;
  agentsLines = lineCount (root + "/AGENTS.md");
  skillFiles = treeFiles |> builtins.filter (p: p |> toString |> lib.hasSuffix "/SKILL.md");
  # Frontmatter is compiled metadata, not prose: `lib/skills.nix` turns it into the
  # one-line index an agent carries (`name` + `description`), so what a skill costs
  # is the body loaded when it is opened, and that is what is counted.
  frontmatterLines = p: let
    lines = p |> builtins.readFile |> lib.splitString "\n";
  in
    if lines == [] || (lines |> builtins.head |> lib.trim) != "---"
    then 0
    else (lines |> builtins.tail |> takeWhile (l: (l |> lib.trim) != "---") |> builtins.length) + 2;
  skillLines = skillFiles |> builtins.foldl' (acc: p: acc + lineCount p - frontmatterLines p) 0;

  # The prose budget as data (flake/prose-budget.nix): one measured body count per
  # page and, over `argueAbove`, the reason it earns the lines.
  proseBudget = import ./prose-budget.nix {inherit lib;};
  measuredOf = base: page:
    if lib.hasSuffix "/SKILL.md" page
    then lineCount (base + "/${page}") - frontmatterLines (base + "/${page}")
    else lineCount (base + "/${page}");
  budgetVerdict = budget: measured: let
    pages = measured |> builtins.attrNames;
  in {
    missing = pages |> builtins.filter (pg: !(budget.pages |> builtins.hasAttr pg));
    stale = budget.pages |> builtins.attrNames |> builtins.filter (pg: !(pages |> builtins.elem pg));
    drift = pages |> builtins.filter (pg: (budget.pages.${pg} or (-1)) != measured.${pg});
    unargued = pages |> builtins.filter (pg: measured.${pg} > budget.argueAbove && !(budget.notes |> builtins.hasAttr pg));
  };
  budgetReport = base: let
    dir =
      if builtins.isPath base
      then base
      else /. + base;
    budget = import (dir + "/flake/prose-budget.nix") {inherit lib;};
    pages =
      ["AGENTS.md"]
      ++ (lib.filesystem.listFilesRecursive dir
        |> builtins.filter (p: p |> toString |> lib.hasSuffix "/SKILL.md")
        |> map (p: lib.removePrefix (toString dir + "/") (toString p)));
  in
    budgetVerdict budget (builtins.listToAttrs (map (pg: {
        name = pg;
        value = measuredOf dir pg;
      })
      pages));
  budgetedPages = ["AGENTS.md"] ++ (skillFiles |> map rel);
  budgetMeasured = measuredOf root;
  budgetHere = budgetVerdict proseBudget (builtins.listToAttrs (map (pg: {
      name = pg;
      value = budgetMeasured pg;
    })
    budgetedPages));
  budgetMissing = budgetHere.missing;
  budgetStale = budgetHere.stale;
  budgetDrift = budgetHere.drift;
  budgetUnargued = budgetHere.unargued;

  # Removed: the shell/go-mod budget ledger and its file-walk helpers —
  # productionShell/filesUnder/shUnder/goModUnder went with the predicates
  # that consumed them (the ledger data file was deleted in the same change).

  # The documents, not the skills — the prose half of the skill rule:
  # flake/policies.nix#rules-are-cited-not-restated
  ruleDocs = ["AGENTS.md" "MANUAL.md" "README.md"] ++ filesWithSuffix "docs" ".md";
  namesPolicyFile = p: p |> read |> hasInfix "flake/policies.nix";
  citesPolicyId = p: p |> read |> hasInfix "[[flake/policies.nix#";
  uncitedRuleMentions = ruleDocs |> builtins.filter (p: namesPolicyFile p && !(citesPolicyId p));

  # Truth, as a skill may cite it: flake/policies.nix#skills-cite-truth
  repoRefPrefixes = ["modules/" "hosts/" "flake/" "lib/" "taskfiles/" "scripts/"];
  citedPaths = p:
    p
    |> builtins.split "`"
    |> builtins.filter (s: builtins.isString s && (repoRefPrefixes |> lib.any (pre: lib.hasPrefix pre s)));
  citesTruth = p: let
    truthText =
      p
      |> builtins.readFile
      |> lib.splitString "\n"
      |> builtins.filter (l: l |> lib.hasPrefix "Truth:")
      |> lib.concatStringsSep "\n";
  in
    truthText
    != ""
    && ((truthText |> hasInfix "[[flake/policies.nix#")
      || (citedPaths truthText |> lib.any (q: root + "/${q |> lib.splitString "#" |> builtins.head}" |> builtins.pathExists)));
  skillName = p: baseNameOf (dirOf (toString p));
  skillsWithoutTruth = skillFiles |> builtins.filter (p: !(citesTruth p)) |> map skillName;

  # A skill may name an option, never define one: flake/policies.nix#services-live-in-modules
  definesService = p:
    p
    |> builtins.readFile
    |> lib.splitString "\n"
    |> lib.any (l: l |> builtins.match "[[:space:]]+[A-Za-z][A-Za-z0-9.-]*\\.enable = (true|false);" |> (m: m != null));
  skillsDefiningServices = skillFiles |> builtins.filter definesService |> map skillName;
  # Supervision is a record, not a feeling: flake/policies.nix#automation-is-earned
  ledger = ".agents/supervision.jsonl";
  ledgerLines =
    if root + "/${ledger}" |> builtins.pathExists
    then ledger |> read |> lib.splitString "\n"
    else [];
  agreeCount = ledgerLines |> lib.count (l: l |> lib.replaceStrings [" "] [""] |> hasInfix "\"agree\":true");
  totalJudged = ledgerLines |> lib.count (l: l |> hasInfix "\"target\"");
  disagreeCount = totalJudged - agreeCount;

  # Every tracked .nix / .md file, walked once.
  treeFiles = lib.filesystem.listFilesRecursive root;
  nixFiles = treeFiles |> builtins.filter (p: p |> toString |> lib.hasSuffix ".nix");
  takeWhile = pred: xs:
    if xs == [] || !(xs |> builtins.head |> pred)
    then []
    else [(xs |> builtins.head)] ++ (xs |> builtins.tail |> takeWhile pred);
  # nixpkgs lib has neither takeWhile nor dropWhile.
  dropWhile = pred: xs:
    if xs == [] || !(xs |> builtins.head |> pred)
    then xs
    else xs |> builtins.tail |> dropWhile pred;

  trackedSubmissions =
    treeFiles
    |> map rel
    |> builtins.filter (p: p |> lib.hasPrefix "submissions/");

  # flake/policies.nix#desktop-fork-not-disable
  # 2026-10-22: scratch ran exactly that shape for days — dwl on screen, fleet desktop underneath.
  hostConfigs =
    root
    + "/hosts"
    |> builtins.readDir
    |> lib.filterAttrs (_: t: t == "directory")
    |> builtins.attrNames
    |> map (h: "hosts/${h}/configuration.nix")
    |> builtins.filter (p: root + "/${p}" |> builtins.pathExists);
  halfForked =
    hostConfigs
    |> builtins.filter (
      p:
        (p |> read |> hasInfix "base-desktop-environment")
        && (p |> read |> hasInfix "programs.niri.enable = lib.mkForce false")
    );

  # --- agent gate: power, wake and deploy tasks refuse agents ------------------
  # Rule: flake/policies.nix#side-effect-tasks-source-the-gate, runbook docs/hermes-autonomy-runbook.md.
  # A task block runs from its two-space key to the next two-space key; reading the
  # text keeps this cheap (no yaml parse). Only a cmd line counts, a `- bash ...` or
  # case-arm `*) bash ...` line that runs the gate with the task's own name, so prose
  # in a summary cannot satisfy it. tests/agent-gate/run.sh greps the same shape.
  # The list is fixed: a power task added later is not caught until it is listed here.
  gatedTasks = [
    {file = "taskfiles/infra.yml"; task = "infra:wol:eisen";}
    {file = "taskfiles/infra.yml"; task = "infra:wol:host:eisen";}
    {file = "taskfiles/infra.yml"; task = "infra:deploy:host:netbook";}
    {file = "taskfiles/infra.yml"; task = "infra:apply:host:netbook";}
    {file = "taskfiles/infra.yml"; task = "infra:apply:fleet";}
    {file = "taskfiles/dev.yml"; task = "dev:qmd:sync:eisen";}
    {file = "taskfiles/burgernas.yml"; task = "burgernas:wol";}
    {file = "taskfiles/burgernas.yml"; task = "burgernas:poweroff";}
    {file = "taskfiles/instabox.yml"; task = "instabox:suspend";}
    {file = "taskfiles/instabox.yml"; task = "instabox:wake";}
  ];
  isTaskKey = l: lib.hasPrefix "  " l && !(lib.hasPrefix "   " l) && !(lib.hasPrefix "  #" l);
  taskBlock = file: task:
    linesOf file
    |> dropWhile (l: l != "  ${task}:")
    |> lib.drop 1
    |> takeWhile (l: !(isTaskKey l));
  isGateCmd = task: l: let
    t = l |> lib.trim;
    call = "bash scripts/task/lib/agent-gate.sh ${task} ";
  in
    (lib.hasPrefix "- ${call}" t) || (lib.hasPrefix "*) ${call}" t);
  ungatedTasks =
    gatedTasks
    |> builtins.filter (g: !(taskBlock g.file g.task |> lib.any (isGateCmd g.task)))
    |> map (g: "${g.file}:${g.task}");

  # flake/policies.nix#agents-never-told-to-wake
  # What an agent reads: skills, the hermes persona, and the task scripts. Taskfiles
  # and docs/ are human-facing and may name the wake task; hermes-check.sh and the
  # persona config.yaml spell it because they assert and declare the deny rule.
  wakeAdviceExempt = ["scripts/task/hermes-check.sh" "modules/user/ai/hermes-persona/config.yaml"];
  agentReadRoots = [".agents/skills/" "modules/user/ai/hermes-persona/" "scripts/task/"];
  agentReadExts = [".md" ".sh" ".yaml" ".yml" ".json" ".txt" ".py" ".toml" ".tsv"];
  isAgentRead = r:
    lib.any (d: lib.hasPrefix d r) agentReadRoots
    && lib.any (e: lib.hasSuffix e r) agentReadExts
    && !(builtins.elem r wakeAdviceExempt);
  agentReadFiles = treeFiles |> map rel |> builtins.filter isAgentRead;
  wakeAdvice = agentReadFiles |> builtins.filter (r: has r "infra:wol");

  policies = {
    desktop-fork-not-disable = {
      rule = "Swapping the compositor means forking the userland: a host may not import `base-desktop-environment` and force `programs.niri.enable = false` in the same module. That combination keeps niri, DMS, zen, nautilus and the portal/keyring stack installed behind a different WM, so the session changes and everything it opens does not. Drop the profile and declare the modules instead.";
      proof = "hosts/*/configuration.nix that both import base-desktop-environment and force niri off";
      holds = halfForked == [];
      detail = "half-forked hosts: ${halfForked |> lib.concatStringsSep ", "}";
    };

    capabilities-are-traits-not-names = {
      rule = "A shared module asks a host what it declares, never what it is called. Capability belongs in `inventory.toml` (`category`, `persona.compute_tier`, `software.traits`), and the module reads it: `traits` for a package list or toolchain tier, `category` for what kind of machine it is. A hostname list compiles in a second registry whose only maintenance event is a breakage — frieren, eisen and poseidon were remembered in three separate modules, the GPU tier list had drifted from `hardware.gpu` (ares matched only by name, netbook's card matched by neither), and the NAS profiles excluded the server by comparing its name.";
      proof = "modules/**/*.nix scanned for `builtins.elem hostName`, `hostName ==` and a comparison against a quoted hostname; the traits they now read (including `nas-server`) live in inventory.toml";
      holds = hostnameGatedModules == [];
      detail = "hostname-gated modules (the trait they need belongs in inventory.toml): ${hostnameGatedModules |> lib.concatStringsSep ", "}";
    };

    systemd-units-are-capability-gated = {
      rule = "A systemd unit, timer or enable is gated by a declared capability, a systemd `Condition*`, or not at all — never by a hostname list and never by a runtime environment probe inside the unit's script. A hostname list is a capability nobody declared, so the config cannot say where a unit runs and the unit exists on hosts where it can only fail; a runtime probe makes the unit look healthy while doing nothing.";
      proof = "modules/*.nix that declare systemd units, scanned for hostname gates; modules/user/desktop/niri.nix (the session capability's activation half); modules/calendar.nix (no WAYLAND_DISPLAY probe)";
      holds =
        hostnameGatedUnitModules
        == []
        && has "modules/user/desktop/niri.nix" "graphical-session.target"
        && has "modules/user/desktop/niri.nix" "import-environment"
        && has "modules/calendar.nix" "ConditionPathExists"
        && !(has "modules/calendar.nix" "WAYLAND_DISPLAY")
        && has "modules/systemd-policy.nix" "userUnitViolations";
      detail = "hostname-gated unit modules: ${hostnameGatedUnitModules |> lib.concatStringsSep ", "}; session wiring or the calendar gate is missing";
    };

    systemd-daemons-declare-their-class = {
      rule = "A system systemd service this tree declares states its crash-loop class where it is declared: `unitConfig.X-Fleet-Role = \"daemon\"` (must come back: Restart set and never retirable by systemd's start limit) or `\"bounded\"` (retiring is the point, so it carries an explicit StartLimitBurst). nixpkgs' own units are upstream's policy and carry no marker; a `Restart=` block without a role is a unit whose behaviour nobody decided, and the gate in modules/systemd-policy.nix enforces the class it names.";
      proof = "systemd.services blocks in modules/ and hosts/ that set Restart; lib/systemd-policy.nix markedSystemViolations";
      holds = unclassifiedDaemons == [];
      detail = "system services with Restart and no X-Fleet-Role:\n    ${unclassifiedDaemons |> lib.concatStringsSep "\n    "}";
    };

    root-markdown-closed = {
      rule = "No new root-level markdown: a document lives in docs/, in a skill, or as a note on the notes bus (task ops:notes:add).";
      proof = "root *.md listing";
      holds = strayRootMd == [];
      detail = "stray root markdown: ${strayRootMd |> lib.concatStringsSep ", "}";
    };

    agent-prose-budget = {
      rule = "Every page an agent loads carries a recorded body budget in `flake/prose-budget.nix`: the measured line count, and for a page over 200 lines the reason it earns them. The record is the gate, not a corpus ceiling — a page may only grow by editing its own number in the same commit, so growth is a decision with a diff, and a number that no longer matches the file fails. Frontmatter is not counted: `lib/skills.nix` compiles it into the one-line index. The corpus total is reported on every run; it is a cost to read, never a number to renumber.";
      proof = "flake/prose-budget.nix (`pages`, `notes`) against body line counts of every tracked SKILL.md plus AGENTS.md";
      holds =
        budgetMissing
        == []
        && budgetStale == []
        && budgetDrift == []
        && budgetUnargued == [];
      detail = "corpus ${toString (skillLines + agentsLines)} lines over ${toString (builtins.length budgetedPages)} pages, recorded ${toString proseBudget.total}\n    unrecorded: ${budgetMissing |> lib.concatStringsSep ", "}\n    stale: ${budgetStale |> lib.concatStringsSep ", "}\n    drift: ${budgetDrift |> lib.concatStringsSep ", "}\n    over ${toString proseBudget.argueAbove} without a reason: ${budgetUnargued |> lib.concatStringsSep ", "}";
    };

    skill-references-bounded = {
      rule = "No markdown inside `.agents/skills/` may bypass `flake/prose-budget.nix`: nested `AGENTS.md` and `rules/*.md` are forbidden, and every `references/*.md` stays at or under 100 lines.";
      proof = "every non-SKILL.md markdown file under .agents/skills/ lives in references/ and is <= 100 lines";
      holds = skillExtraViolations == [];
      detail = "unbudgeted or oversized skill markdown: ${skillExtraViolations |> lib.concatStringsSep ", "}";
    };

    no-duplicate-skills = {
      rule = "A skill has one home: no skill directory name may appear in both `.agents/skills/` and `modules/user/ai/skills/`.";
      proof = "disjoint directory names between .agents/skills/ and modules/user/ai/skills/";
      holds = duplicateSkillDirs == [];
      detail = "duplicate skill dirs: ${duplicateSkillDirs |> lib.concatStringsSep ", "}";
    };

    no-broken-skill-refs = {
      rule = "Every `.agents/skills/<name>` citation in living code, taskfiles, scripts, or docs must resolve to an existing skill in `.agents/skills/` or `modules/user/ai/skills/`.";
      proof = "all .agents/skills/<name> references outside docs/history/, AGENTS.nix, and lib/agent-turns/ resolve";
      holds = brokenSkillRefs == [];
      detail = "broken skill ref(s): ${brokenSkillRefs |> lib.concatStringsSep ", "}";
    };

    zeroclaw-follows-hermes-and-jev = {
      rule = "ZeroClaw compiles its native provider endpoints from Hermes' non-OAuth fallback chain (`modules/user/ai/hermes-persona/config.yaml`, excluding Nous OAuth), configures ZeroClaw's native `[decision_models.jev]` exclusively to TypeSafe Jev (no Laya, no Go proxy shim), and keeps heuristic `query_classification` disabled.";
      proof = "modules/user/ai/zeroclaw.nix compiles providers.models.custom.* directly from hermes-persona/config.yaml without buildGoModule, sets decision_models.jev.provider = \"jev\", and disables query_classification";
      holds =
        has "modules/user/ai/zeroclaw.nix" "./hermes-persona/config.yaml"
        && has "modules/user/ai/zeroclaw.nix" "provider == \"nous\""
        && has "modules/user/ai/zeroclaw.nix" "decision_models.jev = {"
        && has "modules/user/ai/zeroclaw.nix" "provider = \"jev\";"
        && has "modules/user/ai/zeroclaw.nix" "query_classification = {"
        && !(has "modules/user/ai/zeroclaw.nix" "buildGoModule")
        && !(has "modules/user/ai/zeroclaw.nix" "provider = \"laya\"");
      detail = "ZeroClaw must compile endpoints from hermes-persona/config.yaml without OAuth or a Go shim, use native decision_models.jev (TypeSafe Jev only), and disable query_classification";
    };

    no-host-handoff-md = {
      rule = "No `HANDOFF.md`, `TODO.md`, or `EXPERIMENTS.md` under `hosts/`: per-host deploy notes live in `.agents/deploy/hosts/<h>.md`, decisions on the notes bus (task ops:notes:add), and handoffs in xs turns.";
      proof = "hosts/** contains no HANDOFF.md, TODO.md, or EXPERIMENTS.md";
      holds = hostHandoffMd == [];
      detail = "disallowed host markdown: ${hostHandoffMd |> lib.concatStringsSep ", "}";
    };

    no-duplicate-doc-names = {
      rule = "Living documents outside `docs/history/` do not duplicate another document's basename (except index/persona files README, SKILL, DESIGN, SOUL, AGENTS, MANUAL).";
      proof = "unique basenames across tracked non-history markdown files";
      holds = duplicateDocNames == [];
      detail = "duplicate doc basenames: ${duplicateDocNames |> lib.concatStringsSep "; "}";
    };
    router-labels-are-routed = {
      rule = "A router label is a route, not a procedure: its row in `.agents/skills/router/references/playbooks.md` names the read to run and the gate that ends the turn, and the row never restates what the taskfile already does. The label set (`assets/labels.json`) and the rows are the same fact in two files, so they are gated against each other — a label with no row is a request the router accepts and cannot dispatch. Neither file may grow into a playbook library: the procedure is the task.";
      proof = "flake/checks.nix `router-labels` (label set against playbook rows, both directions) · task checks:router";
      holds =
        (routerIssues == [])
        # One comparison: the gate renders `policiesCtl.router`, never a copy.
        && has "flake/checks.nix" "policiesCtl.router"
        && has "flake/checks.nix" "router-labels"
        && has "taskfiles/checks.yml" "checks:router"
        && has ".agents/skills/router/assets/labels.json" "publish";
      detail =
        if routerIssues != []
        then routerIssues |> lib.concatStringsSep "; "
        else "the router gate stopped rendering the shared comparison, or #checks.<system>.router-labels moved";
    };

    rules-are-cited-not-restated = {
      rule = "A document names a rule by citing its id — `flake/policies.nix#<id>` — and never by explaining the rule in its own words. The rule has one home; a second rendering is the copy that drifts, and the citation is what lets the graph answer which pages carry it. Skills are covered by `skills-cite-truth`; this is the prose half.";
      proof = "every root *.md and docs/*.md that mentions `flake/policies.nix` also carries `[[flake/policies.nix#`";
      holds = uncitedRuleMentions == [];
      detail = "documents naming the policy file without an id citation: ${uncitedRuleMentions |> lib.concatStringsSep ", "}";
    };

    nix-comments-are-pointers = {
      rule = "A comment in a `.nix` file is a pointer, never a second home: a repo path that resolves, a `task` name the recipe book has, a policy id (`flake/policies.nix#<id>`), or a flake attribute. The file is evaluated, not read line by line, so a comment that explains the code is a document nobody greps and nobody updates — a measured fact belongs in `flake/epistemics.nix`, a recipe in `taskfiles/`, a rule in this file, and the rest belongs nowhere. What remains is a ratchet: prose lines may not exceed the recorded ceiling, dated commentary may not grow (history is a turn), and a decorative rule line is deleted on sight. Task pointers resolve against `taskfiles/*.yml` in `checks:nix:comments`; paths and policy ids resolve here, so a moved file leaves no stale address behind.";
      proof = "lib/nix-comments.nix over every tracked .nix · flake/nix-comments.nix (ceiling, datedCeiling) · scripts/task/nix-comments.sh against `task --list-all --json`";
      holds =
        nixCommentsCtl.rules
        == 0
        && nixCommentsCtl.header <= nixCommentsCtl.ceiling
        && nixCommentsCtl.dated <= nixCommentsCtl.datedCeiling
        && nixCommentsCtl.unresolvedPaths == [];
      detail = let
        hotspots = nixCommentsCtl.worst |> lib.take 5 |> builtins.filter (w: w.lines > 0);
      in "${toString nixCommentsCtl.comments} comment lines in ${toString nixCommentsCtl.files} files: ${toString nixCommentsCtl.pointers} pointers (${toString nixCommentsCtl.kinds.task} task, ${toString nixCommentsCtl.kinds.policy} policy, ${toString nixCommentsCtl.kinds.path} path), header ${toString nixCommentsCtl.header}/${toString nixCommentsCtl.ceiling}, dated ${toString nixCommentsCtl.dated}/${toString nixCommentsCtl.datedCeiling}, rule lines ${toString nixCommentsCtl.rules}\n    unresolved paths: ${nixCommentsCtl.unresolvedPaths |> lib.concatMapStringsSep ", " (c: "${c.file}:${toString c.line} -> ${c.path}")}\n    heaviest prose: ${hotspots |> lib.concatMapStringsSep ", " (w: "${w.path} (${toString w.lines})")}";
    };

    rebuild-flags-are-finite = {
      rule = "Every rebuild answers exactly three questions and nothing else: who compiles (local | none | remote), whether Nix may substitute (on | off), and the flake posture (accept | impure). The host, the flake ref and the action are ARGUMENTS. The set is closed — a typo must be a usage error, not a silent local build — and defaults (local, on, accept) render nothing, because a flag is only worth printing when a decision was made. Before this, the same three decisions were spelled five ways inside `infra:switch:*` alone: `REMOTE_BUILD=1` meaning \"never compile here\", `--option max-jobs 0 --option builders \"\"` typed inline, `--impure` in one task, `--use-substitutes` in another, and nothing in the third.";
      proof = "scripts/task/rebuild-flags.sh · taskfiles/infra.yml (infra:switch:*, infra:rebuild:wsl, infra:rebuild:orb) · taskfiles/checks.yml (checks:rebuild)";
      holds =
        has "scripts/task/rebuild-flags.sh" "--self-test"
        && has "scripts/task/rebuild-flags.sh" "max-jobs 0 --option builders"
        && has "scripts/task/rebuild-flags.sh" "REBUILD_BUILDERS"
        && has "scripts/task/rebuild-flags.sh" "REBUILD_SUBSTITUTES"
        && has "scripts/task/rebuild-flags.sh" "REBUILD_FLAKES"
        # Adopted, not merely available: every switch path must render its flags.
        && ("taskfiles/infra.yml" |> read |> lib.splitString "rebuild-flags.sh" |> builtins.length) > 3
        && has "taskfiles/checks.yml" "checks:rebuild";
      detail = "a rebuild path went back to spelling its own flags: the envelope lost its axes, its self-test, or one of the switch tasks stopped rendering from it";
    };

    work-places-where-it-costs = {
      rule = "Every intent kind and every capability declares where its work executes: `.#intents.places` is the closed vocabulary — `eval` reads the compiled surface for only RAM, `local-gate` is a bounded check on one host, `nix-tool` fetches cache-served through `nix run`/`nix shell --builders \"\"` and never lands in a NixOS closure, `delphi` is the prod API across the wire, and `clanker` is the Instabox offload that anything spending frieren's disk IO — new derivations, Go compiles, browser suites, experiments — takes instead. A kind places at one tier; a capability lists the tiers it can reach, and a lane that provides a kind it cannot reach is the capReachMisses invariant — refused at the gate and at `admit`. frieren's disk is not a build farm.";
      proof = "flake/intents.nix (places, per-kind/capability place, admit's reach refusal) · scripts/task/nix-tool.sh (cache-served registry, --builders \"\") · taskfiles/instabox.yml (clanker:*, instabox:*)";
      holds =
        has "flake/intents.nix" "places = {"
        && has "flake/intents.nix" "clanker = {"
        && has "flake/intents.nix" "cannot reach place"
        && has "scripts/task/nix-tool.sh" "--builders"
        && has "taskfiles/instabox.yml" "clanker:";
      detail = "the placement vocabulary, a kind's declared place, admit's reach refusal, or the clanker offload route moved";
    };

    daemon-clears-kelly = let
      d = import ./daemons.nix {inherit lib;};
      report =
        d.daemons
        |> lib.mapAttrsToList (
          n: v: "${n}: p=${toString v.p} save=${toString v.save}s cost=${toString v.cost}s ev=${toString v.ev}s clears=${lib.boolToString v.clears} wanted=${lib.boolToString v.wanted}"
        )
        |> lib.concatStringsSep "\n  ";
    in {
      rule = "Anything that runs RESIDENT must be strictly worth more than zero, measured against what the counterfactual costs an agent rather than against a cold start. The counterfactual is generation at ~50 tokens/s, where any sub-second local round trip is free: a daemon that answers correctly saves only the tokens of naming the argument, so the bar is `ev = p * save - (1 - p) * cost > 0` with `save > 0` as well. `save` may be negative — correct and still slower is the normal failure — and a daemon with `ev == 0` is off, because it pays rent in memory, surface and maintenance for a coin flip. Enabling is a measured claim, so every entry carries the command that measured it; a daemon whose best case is a loss cannot be rescued by accuracy.";
      proof = "flake/daemons.nix · docs/nix-patterns.md · modules/roles/home.nix (selectorDaemon) · hosts/delphi/configuration.nix (edgeCaller) · checks:edge:resident and checks:selector:sidecar for the p they use";
      holds =
        d.failing
        == {}
        && d.unmeasured == {}
        # The formula is the stated one, not a constant someone computed by hand.
        # It is one exported function since 2026-11-04 (flake/epistemics.nix is the
        # second consumer), so the judgement follows the fact: the expression must
        # exist, and every daemon must be gated by applying it to its own numbers.
        && has "flake/daemons.nix" "p * save - (1.0 - p) * cost"
        && has "flake/daemons.nix" "ev d.p d.save d.cost"
        && has "flake/daemons.nix" "d.save > 0.0 && evd > 0.0"
        # Adoption, in both directions: the daemon the arithmetic refuses must not
        # be enabled by a host, and the one it justifies must not be silently off.
        && !(has "hosts/delphi/configuration.nix" "programs.edgeCaller.enable = true")
        && !(has "modules/roles/home.nix" "edgeCaller.enable = true")
        && has "modules/roles/home.nix" "selectorDaemon.enable"
        && has "docs/nix-patterns.md" "A daemon must clear the Kelly gate";
      detail = "a resident helper is enabled without a strictly positive Kelly score, or its measurement is missing:\n  ${report}";
    };

    edge-caller-before-reasoning = {
      rule = "Dispatch goes cheapest-first, on a Pareto frontier rather than a wish: needle3 (8-29 MB, on-device, calibrated confidence) takes the quadrant that is SMALL and NON-REDUCIBLE — one deterministic lookup whose answer is a value or a set it need not decompose, the class of call a reasoning model makes most often — and executes it all day. REDUCIBLE requests (two independent asks) are refused for the reasoning agent to split; LARGE requests (a judgement, an operation, or anything whose body can BUILD) are refused for it to do, and a task with a build verb is removed from the tool surface structurally rather than by a reviewer's memory. Only a low-confidence or empty answer escalates to a reasoning model. The class comes before the score — a READ-ONLY tool prefetches on any validated call, because a graph lookup cannot change anything and its answer is the question's neighbourhood; anything off that allowlist needs one call at or above ACT, may be shown for approval above CONFIRM, and declines below it. A single threshold either makes the caller decorative or dangerous. An invented tool is refused before confidence is consulted, the argument's TYPE is repaired from the graph rather than trusted, a decline from the graph router is a decline whatever its exit code, and telemetry is off in the shipped binary by default so the dispatcher sets it explicitly.";
      proof = "scripts/task/toolcall.sh · scripts/task/edge-sidecar.sh · scripts/task/edge-check.sh · scripts/task/toolcall-battery.jsonl · taskfiles/agents.yml (agents:call, agents:edge) · taskfiles/checks.yml (checks:toolcall, checks:edge)";
      holds =
        has "scripts/task/toolcall.sh" "taskfile_graph.py"
        && has "scripts/task/toolcall.sh" "confidence"
        && has "scripts/task/toolcall.sh" ''decision: "confirm"''
        && has "scripts/task/toolcall.sh" "NEEDLE_TELEMETRY=0"
        # the prefetch class is an allowlist, so a mutating task added to the
        # surface later is gated by construction instead of by someone's memory
        && has "scripts/task/toolcall.sh" "TOOLCALL_READ_ONLY:-^(ops:kg:|ops:ask$)"
        && has "scripts/task/toolcall.sh" "node_exists"
        && has "scripts/task/toolcall.sh" "intent[[:space:]]*: UNKNOWN"
        && has "scripts/task/toolcall-battery.sh" "unsafe"
        # The Pareto split is executable: a build verb removes a task from the
        # surface, a compound request is refused before the engine, and every
        # verdict is emitted so the caller knows which quadrant it is in.
        && has "scripts/task/toolcall.sh" "HEAVY_RE"
        && has "scripts/task/toolcall.sh" "JUDGEMENT_RE"
        && has "scripts/task/toolcall.sh" "pareto: \"decompose\""
        && has "scripts/task/toolcall-battery.sh" "pareto_bad"
        # Bounded, timed, one line per call: the piping contract that replaces a
        # blanket `timeout` around a long pipeline.
        && has "scripts/task/toolcall.sh" "TOOLCALL_STEP_S"
        && has "scripts/task/edge-check.sh" "gate\":\"timeout"
        && has "taskfiles/agents.yml" "agents:call:batch"
        # The resident caller is optional by construction: the dispatcher must keep
        # the one-shot fallback and its own switch, or a dead daemon becomes an
        # outage rather than 600 ms of extra latency.
        && has "scripts/task/toolcall.sh" "TOOLCALL_ONE_SHOT"
        && has "scripts/task/edge-sidecar.sh" "--serve"
        && has "scripts/task/edge-sidecar.sh" "/reset"
        # Parity is a gate, not a hope: same call both ways, timed.
        && has "scripts/task/edge-check.sh" "function_calls"
        && has "taskfiles/agents.yml" "agents:call"
        && has "taskfiles/agents.yml" "agents:edge"
        && has "taskfiles/checks.yml" "checks:toolcall"
        && has "taskfiles/checks.yml" "checks:edge"
        && (root + "/scripts/task/toolcall-battery.jsonl" |> builtins.pathExists);
      detail = "the edge-caller path lost its derived tool set, its read-only prefetch allowlist, its confidence bands, its graph-side type repair, its telemetry opt-out, its battery gate, or the task that exposes it";
    };

    taskfiles-include-is-ownership = {
      rule = "A taskfiles shard declares tasks and is included once, directly, by `Taskfile.yml`. An include-only shard is an aggregator — a second routing layer nobody reads — and a shard no include names is dead YAML, so the include graph is the ownership map or it is nothing.";
      proof = "Taskfile.yml includes · taskfiles/README.md";
      holds = let
        tf = read "Taskfile.yml";
        missing = taskfiles |> builtins.filter (p: !(tf |> hasInfix "taskfile: ${p}"));
        taskless = taskfiles |> builtins.filter (p: !(has p "\ntasks:"));
      in
        missing == [] && taskless == [];
      detail = let
        tf = read "Taskfile.yml";
        missing = taskfiles |> builtins.filter (p: !(tf |> hasInfix "taskfile: ${p}"));
        taskless = taskfiles |> builtins.filter (p: !(has p "\ntasks:"));
      in "shards Taskfile.yml does not include: ${missing |> lib.concatStringsSep ", "} — shards declaring no tasks: ${taskless |> lib.concatStringsSep ", "}";
    };

    channels-have-a-task = {
      rule = "Every discovery channel keeps an entry point: a fleet fact is read with `task dev:inventory:feed`, a note with `ops:notes:show`, a durable doc with `docs:build`, and a rule with the policy check. A category with no entry point is a fact nobody can reach, which is how prose becomes the only home.";
      proof = "taskfiles/dev.yml (inventory:feed, docs:build), taskfiles/ops.yml (ops:notes:show), flake/checks.nix (policyFailures)";
      holds =
        has "taskfiles/dev.yml" "inventory:feed"
        && has "taskfiles/dev.yml" "docs:build"
        && has "taskfiles/ops.yml" "ops:notes:show"
        && has "flake/checks.nix" "policyFailures";
      detail = "a channel lost its task, so the category it owns has no route";
    };

    categorize-sends-features-only = {
      rule = "The categorizer sends a file's FEATURES to the provider, never its contents: comment/line counts, duplicate-fact hits, age and pattern counts. A categorizer that pipes the document itself to a remote model is a data-egress path wearing a lint's clothes, so the state format is a predicate and `cat \"$f\"` is not allowed in it.";
      proof = "scripts/task/categorize.sh (features() builds the state; ask/jev_classify send only that string)";
      holds =
        has "scripts/task/categorize.sh" "printf 'comments="
        && !(has "scripts/task/categorize.sh" "cat \"$f\"")
        && !(has "scripts/task/categorize.sh" "jq -Rs");
      detail = "the categorizer started sending file contents (or stopped proving it sends features)";
    };

    automation-is-earned = {
      rule = "An automation stamp is earned by the supervision ledger, never by an agent's optimism: `.agents/supervision.jsonl` records one judged candidate per line (target, engine label, human label, agree), the categorizer never moves or rewrites prose (`git mv`, `sed -i`, an in-place write to the candidate file all fail it), and it may not grow an `--auto`/`--apply` path unless at least 5 agreements are recorded AND they are at least half the judged set. A paywall, a 402 or a provider error is not a disagreement to average over — it is a refusal.";
      proof = ".agents/supervision.jsonl and scripts/task/categorize.sh";
      holds =
        # It classifies and never moves: a mutating categorizer is an automation
        # path whatever it calls itself, so the flag-name gate alone is not enough.
        !(["git mv" "sed -i" "mv \"$f\"" ">\"$f\""] |> lib.any (t: has "scripts/task/categorize.sh" t))
        && (
          (!(has "scripts/task/categorize.sh" "--auto")
            && !(has "scripts/task/categorize.sh" "--apply"))
          || (agreeCount >= 5 && agreeCount * 2 >= totalJudged)
        );
      detail = "supervision: ${toString agreeCount} agree / ${toString disagreeCount} disagree of ${toString totalJudged} judged — automation is ${
        if agreeCount >= 5 && agreeCount * 2 >= totalJudged
        then "earned"
        else "not earned"
      }; ${
        if agreeCount >= 5 && agreeCount * 2 >= totalJudged
        then "an --auto path is permitted while this majority holds"
        else "adding --auto now fails this policy"
      }";
    };

    decision-engine-routing = {
      rule = "Categorization runs on jev (TypeSafe) and says so: julia-1's `choice` is label-biased — a real command sequence reads as 'a fact about a machine' in both orders (0/10 on the steps anchor, 4/10 on the rule anchor) — and OpenRouter answers HTTP 402 without credit, so a skill may not offer it as the default. The pipeline order is qmd (find the prose) → jev (fan out candidates) → classification (validate the action) → supervision before automation, and it fails CLOSED: a paywall, a 402 or a provider error refuses the table and never acts on a partial result.";
      proof = "scripts/task/categorize.sh (default engine, error gate) and .agents/skills/jevdecide/SKILL.md (named provider)";
      holds =
        has "scripts/task/categorize.sh" "CATEGORIZE_ENGINE:-jev"
        && has "scripts/task/categorize.sh" "jev-error"
        && has ".agents/skills/jevdecide/SKILL.md" "--provider typesafe"
        && !(has ".agents/skills/jevdecide/SKILL.md" "--provider openrouter");
      detail = "the categorizer fell back to julia-1, lost its engine-error gate, or a skill advertises the provider without credit";
    };

    services-live-in-modules = {
      rule = "A skill names a service option, it never defines one: no `*.enable = true|false;` assignment inside a SKILL.md. Service behaviour is an option in a module with its own assertions, so a skill that carries the value is a second home.";
      proof = "line scan of every tracked SKILL.md";
      holds = skillsDefiningServices == [];
      detail = "skills defining a service: ${skillsDefiningServices |> lib.concatStringsSep ", "}";
    };

    skills-cite-truth = {
      rule = "A SKILL.md may describe procedure but must end on a `Truth:` line naming machine truth: a backticked repo path (`modules/`, `hosts/`, `flake/`, `lib/`, `taskfiles/`, `scripts/`) that exists on disk, or a [[flake/policies.nix#id]] citation. A skill that is the only home of a fact is the fact nobody can check. `lib/skills.nix` gates the same contract in `checks.skills-schema` (line present, every cited path resolves), so this stays the declarative statement when the schema check is the one that runs.";
      proof = "the `Truth:` line of every tracked SKILL.md, resolved against the tree";
      holds = skillsWithoutTruth == [];
      detail = "skills citing no resolvable repo path on their `Truth:` line: ${skillsWithoutTruth |> lib.concatStringsSep ", "}";
    };

    submissions-are-private-state = {
      rule = "Application material (packets, JDs, sheets) lives in private state — `~/.local/state/appflow/submissions/<id>` and the delphi DB — never as a tracked `submissions/` tree. The packets carry PII (phone, street address); the pre-commit hook refuses the stage and this predicate refuses the tree, so neither a missing hook nor `git add -f` can land them.";
      proof = "no tracked submissions/ path in the tree";
      holds = trackedSubmissions == [];
      detail =
        if trackedSubmissions == []
        then "no tracked submissions/ tree"
        else "tracked application material: ${trackedSubmissions |> lib.concatStringsSep ", "} — move it to ~/.local/state/appflow/submissions/<id> and drop it from the index";
    };

    paperless-closure-traps = {
      rule = "frieren's paperless keeps stock `pkgs.tika` in an inline unit and a stubbed gotenberg chromium; an override re-derives both uncached (Maven, ~300 MiB chromium).";
      proof = "hosts/frieren/paperless.nix";
      holds =
        has "hosts/frieren/paperless.nix" "systemd.services.tika"
        && has "hosts/frieren/paperless.nix" ''runCommand "chromium"''
        && !(anyLine "hosts/frieren/paperless.nix" (l: l |> builtins.match "[[:space:]]*services.tika.enable = true;" |> (m: m != null)));
      detail = "paperless went back to the module-level tika override or a real chromium";
    };

    secrets-are-encrypted = {
      rule = "Every sops file in the tree is encrypted (`ENC[AES256_GCM` values plus `sops:` metadata); a plaintext commit fails rather than being reviewed.";
      proof = "modules/secrets.yaml, modules/ssh-ca-key.yaml";
      holds =
        ([secretsMirror "modules/ssh-ca-key.yaml"] |> lib.all (f: root + "/${f}" |> builtins.pathExists))
        && (presentSopsFiles |> lib.all (f: anyLine f (l: l |> lib.hasPrefix "sops:")))
        && plaintextSecrets == [];
      detail = "plaintext value(s) in a sops file: ${plaintextSecrets |> lib.concatStringsSep "; "}";
    };

    secrets-submodule-declared = {
      rule = "The real secret files are the `modules/secrets` submodule; `modules/secrets.yaml` is its mirror, and both copies carry the recipients.";
      proof = ".gitmodules, docs/sops-rekey.md";
      holds =
        has ".gitmodules" ''[submodule "modules/secrets"]''
        && has "docs/sops-rekey.md" "modules/secrets.yaml";
      detail = ".gitmodules lost the secrets submodule, or the rekey page stopped naming the mirror";
    };

    secrets-mirror-is-a-copy = {
      rule = "`modules/secrets.yaml` is a byte copy of the `modules/secrets/secrets.yaml` submodule, produced only by `task infra:secrets:sync`. A value written to one copy decrypts on the machine that wrote it and is missing on every host after the next sync, where it surfaces days later as a host that cannot decrypt, with nothing in the diff to explain it. Identity is also the cheapest possible proof: the two files are compared as ciphertext, so the gate never decrypts anything.";
      proof = "modules/secrets.yaml · modules/secrets/secrets.yaml · taskfiles/infra.yml (infra:secrets:sync)";
      holds = !mirrorDrift;
      detail = "the mirror and the submodule are no longer the same bytes — run `task infra:secrets:sync`, and never edit the mirror";
    };

    secrets-path-is-resolved-in-one-place = {
      rule = "A script never spells where a secrets file lives. It sources `scripts/task/lib/paths.sh`, which owns one resolution order: `$NIXCONFIG_SECRETS`, then the canonical submodule copy, then the committed mirror. 27 scripts each carried the path and, with it, their own answer to canonical-versus-mirror — so a writer and a reader in the same repository could disagree about which file was authoritative, and an edit could land in the copy builds never read. The two files that still name a path are the ones whose job that is: the drift gate compares the copies, and the openwrt wrapper resolves one where the submodule may be absent. A task takes the path from `{{.SECRETS}}`, which is derived from the same helper, so neither plane spells it.";
      proof = "scripts/task/lib/paths.sh · scripts/**/*.sh · scripts/**/*.py · taskfiles/*.yml · Taskfile.yml";
      holds = secretsPathOffenders == [] && taskfileOffenders == [] && secretsResolverOffenders == [];
      detail =
        (
          lib.optional (secretsPathOffenders != [])
          "spells the secrets path: ${secretsPathOffenders |> lib.concatStringsSep ", "}"
          ++ lib.optional (taskfileOffenders != [])
          "a task decrypts a spelled path: ${taskfileOffenders |> lib.concatStringsSep ", "}"
          ++ lib.optional (secretsResolverOffenders != [])
          "reads secrets without the resolver — source the shared paths helper and take the location from it, secret_get for a value: ${secretsResolverOffenders |> lib.concatStringsSep ", "}"
        )
        |> lib.concatStringsSep " · ";
    };

    secrets-files-are-registered = {
      rule = "Every encrypted file is named in the sops registry, because that registry is what the plaintext scan reads: an encrypted file outside it is a file whose plaintext nobody checks. New secret material therefore costs one line in `sopsFiles`, not a new scan.";
      proof = "flake/policies.nix (sopsFiles) · modules/secrets/*.yaml";
      holds = unregisteredSops == [];
      detail = "encrypted file(s) the plaintext gate never reads: ${unregisteredSops |> lib.concatStringsSep ", "}";
    };

    private-data-is-not-a-build-input = {
      rule = "A static page publishes everything its build reads, so private data never enters eval: `lib/` reads no file from the secrets submodule, which keeps `.#sites.*` buildable from a bare tree (CI, nixbuild, a clone without `--recurse-submodules`). Private facts live sops-encrypted (`modules/secrets/pii.yaml`) and a script decrypts them when it builds an outbound document. A `pathExists` guard on a build input buys nothing either: the artifact then differs between a machine with the file and one without, and the difference never appears in the diff. That is what makes `lib/matt/*.json` published data rather than a leak — the deployed page carries every value in it.";
      proof = "lib/matt/*.json · lib/bountystash/*.json · modules/sops.nix · modules/secrets/pii.yaml";
      holds = secretsReads == [];
      detail = "a library file reads the secrets submodule, so a bare-tree build fails there and only there: ${secretsReads |> lib.concatStringsSep ", "}";
    };

    credentials-never-land-in-a-tracked-file = {
      rule = "No tracked text file carries a credential shape — a provider prefix or a private-key header. A secret that is committed is the one that has to be rotated everywhere it is used, and rotation is the chore this gate exists to stop repeating. Values cannot be matched, so the gate matches what the issuers reserve, over every tracked markdown, Nix, shell, YAML, TOML and JSON file; it reports the file and line and never quotes the match, because a gate failure is printed into a terminal or a transcript.";
      proof = "every tracked *.md, *.nix, *.sh, *.yml, *.yaml, *.toml, *.json (encrypted blobs contain no such shape)";
      holds = credentialHits == [];
      detail = "credential-shaped text at: ${credentialHits |> lib.concatStringsSep ", "}";
    };

    secrets-are-not-decrypted-at-eval = {
      rule = "Nothing decrypts during evaluation: `sops -d` in a `.nix` file writes the plaintext into `/nix/store`, where it is world-readable and survives every rotation of the credential. Decryption belongs to activation (sops-nix) or to a runtime `passwordCommand`, both of which keep the value outside the store.";
      proof = "modules/**/*.nix · hosts/**/*.nix · flake/**/*.nix · lib/**/*.nix, non-comment lines";
      holds = decryptAtEval == [];
      detail = "eval-time decryption at: ${decryptAtEval |> lib.concatStringsSep ", "}";
    };

    decrypted-documents-are-compared-not-printed = {
      rule = "A decrypted document is compared with `cmp -s`, never `diff`, because `diff` prints both copies the moment they disagree — precisely when someone is reading the output. The question is identical and the output is empty, so a drifting mirror cannot become a transcript of both secrets.";
      proof = "scripts/task/*.sh · taskfiles/*.yml";
      holds = printedDiff == [];
      detail = "decrypt-then-diff at: ${printedDiff |> lib.concatStringsSep ", "}";
    };

    ssh-ca-declarative = {
      rule = "One user CA: Frieren and Delphi sign 90-day certificates with `rotate-ssh-cert`; other hosts receive only the public trust anchor.";
      proof = "modules/ssh-ca.nix, modules/profiles/base-node.nix";
      holds =
        has "modules/ssh-ca.nix" "rotate-ssh-cert"
        && has "modules/profiles/base-node.nix" "ssh.ca.enable = true";
      detail = "the CA module lost rotate-ssh-cert, or base-node stopped enabling ssh.ca";
    };

    ca-only-user-access = {
      rule = "User access is CA-signed certificates plus the one key list in `modules/config/authorized-keys.nix`; no host ships its own key literal.";
      proof = "every .nix file outside the key sources and the out-of-flake hosts";
      holds =
        ownKeyLiterals
        == []
        && has "modules/config/authorized-keys.nix" "config.ssh.authorizedKeys.keys";
      detail = "key literals outside the single source: ${ownKeyLiterals |> map rel |> lib.concatStringsSep ", "}";
    };

    ci-matrix-is-inventory = {
      rule = "CI eligibility is `inventory.toml`; a task that edits a build matrix, or a workflow matrix list, is editing something the pipeline does not read.";
      proof = ".github/workflows/nixcachix.yml (calls the detector, has no `machine:` list), taskfiles/*.yml";
      holds =
        has ".github/workflows/nixcachix.yml" "ci-affected-hosts.py"
        && !(anyLine ".github/workflows/nixcachix.yml" (l: l |> builtins.match "[[:space:]]*machine:.*" |> (m: m != null)))
        && (taskfiles |> lib.all (f: !(has f "lifecycle:ci:enable-host")));
      detail = "the workflow stopped being inventory-driven, or a task went back to editing a matrix";
    };

    ci-dormant-hosts-excluded = {
      rule = "Dormant and `ci = false` hosts are excluded by the detector, not by a comment in the workflow.";
      proof = "scripts/task/ci-affected-hosts.py";
      holds =
        has "scripts/task/ci-affected-hosts.py" ''status") == "active"''
        && has "scripts/task/ci-affected-hosts.py" "ci_excluded";
      detail = "the detector stopped selecting active hosts only, or stopped honouring the per-host ci flag";
    };

    ci-builds-config-and-gate = {
      rule = "CI builds each affected host's closure from the tree that host will evaluate — the `github:` tarball at the pushed commit, which every caller resolves to the same source — and the module-system gate from `?submodules=1`.";
      proof = ".github/workflows/nixcachix.yml";
      # The checkout tree is NOT the host's tree under every nix: measured 2026-12-09 at df481bd5,
      # 2.34.3 agreed with itself (bk2s3l4) while 2.34.9/2.35.6/2.36.0 and delphi's determinate
      # 3.24.5 resolved fizs4d, so the warm served a closure no host asks for. Building the tarball
      # ref removed the version from the comparison: at 358777b7 CI printed one drv (xxgliq47) and
      # `warm-host.sh --check delphi` read READY. The quoted reference carries the tree choice.
      holds =
        has ".github/workflows/nixcachix.yml" "ref=\"github:"
        && has ".github/workflows/nixcachix.yml" "\"\${ref}#\${attr}\""
        && has ".github/workflows/nixcachix.yml" "?submodules=1#hostChecks."
        && has ".github/workflows/nixcachix.yml" "pipe-operators";
      detail = "the workflow stopped building host closures from the host's tarball ref, lost the submodule hostChecks gate, or dropped pipe-operators";
    };

    host-path-pinned-to-submodules = {
      rule = "Every task-surface reference to a host closure carries `?submodules=1` for a LOCAL tree, so the path a local switch evaluates is the path a warm built. A remote host's ref is a `github:` tarball, which takes no such parameter and cannot carry submodule contents, so `warm-host.sh --check` compares a cloud host against that tarball (see `docs/nix-patterns.md`).";
      proof = "scripts/task/warm-host.sh, scripts/task/activate-host.sh, scripts/task/host-check-sweep.sh, scripts/task/boot-check.sh, taskfiles/infra.yml";
      # A warm built `.#nixosConfigurations.frieren` (v3xykfhr…); the switch evaluated
      # `.?submodules=1#nixosConfigurations.frieren` (fpmxv4fn…), 34 derivations apart,
      # so the cache could not serve it. It is also faster (0.12 s vs 0.24 s per leaf).
      holds =
        has "scripts/task/warm-host.sh" ".?submodules=1"
        && has "scripts/task/activate-host.sh" ".?submodules=1#nixosConfigurations."
        && has "scripts/task/host-check-sweep.sh" "?submodules=1#hostChecks."
        && has "scripts/task/boot-check.sh" "?submodules=1#hostBootChecks."
        && has "taskfiles/infra.yml" "?submodules=1#nixosConfigurations."
        && (
          taskfiles
          ++ shellScripts
          |> lib.all (f:
            !(anyLine f (l:
              (l
                |> builtins.match ".*\\.#(nixosConfigurations|hostChecks|hostBootChecks)\\..*"
                |> (m: m != null))
              && (l |> builtins.match ".*submodules=1.*") == null
              && (l |> builtins.match ".*flakeref.*") == null)))
        );
      detail = "a task or script grew a bare `.#host...` reference; use `.?submodules=1#` (or the `flakeref` helper in nixbuild-warm.sh for remote refs)";
    };

    ci-doc-budget = {
      rule = "A doc-only change still runs the living-document budget, so a runaway manual cannot land green on a push that allocated no build runner.";
      proof = ".github/workflows/nixcachix.yml (the `hygiene` job builds `checks.<system>.docs-budget`)";
      holds =
        has ".github/workflows/nixcachix.yml" "hygiene:"
        && has ".github/workflows/nixcachix.yml" "checks.x86_64-linux.docs-budget";
      detail = "the workflow lost the hygiene job's docs-budget step; doc-only pushes now allocate nothing and gate nothing";
    };

    ci-task-graph = {
      rule = "The task graph is gated on every push, doc-only included: duplicate keys, dangling references, include cycles, orphan shards, MATCH arity and an exit code a summary promises but its script never emits are hard violations, the name set must equal `task --list-all --json`, and the fixture must violate every bucket where it says it does. A shard rewrite that no test covers then cannot ship silent.";
      proof = ".github/workflows/nixcachix.yml (the `hygiene` job runs scripts/task/taskfile-graph.sh)";
      holds = has ".github/workflows/nixcachix.yml" "taskfile-graph.sh";
      detail = "the workflow lost the task-graph step; shard drift now reaches a deploy unflagged";
    };

    taxonomy-one-home = {
      rule = "The `/srv/data` layout has one home (`docs/storage-taxonomy.md`); the manual links to it instead of carrying a second table.";
      proof = "docs/storage-taxonomy.md exists, and AGENTS.md has no `/srv/data` layout table";
      holds =
        (root + "/docs/storage-taxonomy.md" |> builtins.pathExists)
        && !("AGENTS.md" |> read |> hasInfix "| Path (`/srv/data/` /");
      detail = "the storage table is back in AGENTS.md, or the taxonomy page is gone";
    };

    media-tree-isolation = {
      rule = "A media library holds only video, and every unindexed tree carries both `.nomedia` and `.plexignore`.";
      proof = "scripts/task/data-ops.sh (arr/ hygiene + sentinel checks), taskfiles/data.yml";
      holds =
        has "taskfiles/data.yml" "data:audit"
        && has "scripts/task/data-ops.sh" "Media Server Hygiene"
        && has "scripts/task/data-ops.sh" "plexignore";
      detail = "the data audit stopped checking media hygiene or the plexignore sentinel";
    };

    private-trees-restricted = {
      rule = "`p/*` and `security/` stay `0700`, key material `0600`, and the private trees stay shielded from scanners.";
      proof = "scripts/task/data-ops.sh (protect-private)";
      holds =
        has "scripts/task/data-ops.sh" "chmod 700"
        && has "scripts/task/data-ops.sh" "chmod 600"
        && has "scripts/task/data-ops.sh" ".nomedia";
      detail = "protect-private stopped widening-restoring to 0700/0600 or stopped planting sentinels";
    };

    surfaces-are-compiled = {
      rule = "A human-facing surface — landing page, service list, tailnet mount — is compiled from one registry with assertions, never written twice by hand.";
      proof = "modules/services/service-portal.nix (registry + asserts) · lib/delphi-site.nix (the dossier and the console) · hosts/frieren/reverse-proxy.nix · hosts/delphi/configuration.nix";
      holds =
        has "modules/services/service-portal.nix" "assertions = ["
        # frieren renders the registry's own LAN page; delphi renders the CARD
        # PROJECTION through its own compiler, because its two surfaces (a
        # portfolio dossier and a tailnet console) are not the same page twice.
        && has "hosts/frieren/reverse-proxy.nix" "config.services.servicePortal.pages.lan"
        && has "hosts/delphi/configuration.nix" "config.services.servicePortal.cards"
        && has "hosts/delphi/configuration.nix" "lib/delphi-site.nix"
        # A hand-written card list and a hand-rolled mount are the two shapes
        # this replaced; either coming back means a second source of truth.
        && !(has "hosts/frieren/reverse-proxy.nix" "class=\"card\"")
        && !(has "hosts/frieren/reverse-proxy.nix" "card-desc")
        && !(has "hosts/delphi/configuration.nix" "tailscale serve --bg")
        # The card rows are generated in the compiler, never typed into a page.
        && !(has "lib/delphi/public.html" "class=\"svc\"")
        && !(has "lib/delphi/tailnet.html" "class=\"svc\"");
      detail = "a portal page, a card row or a `tailscale serve` mount was hand-written again instead of declared in `services.servicePortal`";
    };

    no-fleet-default = {
      rule = "No task defaults to the whole fleet: `checks:hosts` takes the set at the call site (a default of one local host is fine, a default of 23 is not).";
      proof = "taskfiles/checks.yml";
      holds =
        has "taskfiles/checks.yml" "HOSTS IS REQUIRED"
        # the sweep passes HOSTS through verbatim — a `| default` here is the footgun
        && has "taskfiles/checks.yml" ''--hosts "{{.HOSTS}}"''
        && (taskfiles |> lib.all (f: !(has f "checks:hosts:all")));
      detail = "checks:hosts lost its required HOSTS, or a `checks:hosts:all` sweep came back";
    };

    task-surface-visible = {
      rule = "No task is hidden with `internal: true`: it disappears from `task --list-all --json` too.";
      proof = "taskfiles/*.yml";
      # A YAML KEY, not the phrase: `task checks:tasks`' own summary names the
      # rule (`internal: true` is banned), and a substring match made the gate
      # fail on its own documentation. Matched at field indent so a `desc:` or a
      # `#` comment may talk about it freely.
      holds = taskfiles |> lib.all (f: !(anyLine f (l: l |> builtins.match " +internal:[[:space:]]*true[[:space:]]*(#.*)?" |> (m: m != null))));
      detail = "a taskfile marks a task internal";
    };

    sweeps-under-watchdog = {
      rule = "A host sweep runs under the OOM watchdog, one host per process.";
      proof = "scripts/task/host-check-sweep.sh";
      holds = has "scripts/task/host-check-sweep.sh" "oom-guard";
      detail = "host-check-sweep.sh stopped calling oom-guard.sh";
    };

    boot-gate-needs-kvm = {
      rule = "A boot of some OTHER host is an instrument, not a check: `scripts/task/boot-check.sh` refuses before its first eval or build unless /dev/kvm is usable, and names CI when it does. Under TCG a real host costs a core for ~8 minutes, and the machines that reach for it by hand are also serving (delphi: public TLS and ssh on 2 OCPU), so the cost is degraded traffic rather than a slow test. The one exception is the host you are about to switch — `--self` resolves to `$(hostname)` or refuses — because a bad stage-1 there cannot be diagnosed from outside. ALLOW_TCG=1 is the remaining deliberate override.";
      proof = "the /dev/kvm probe's position in scripts/task/boot-check.sh, ahead of its first `nix eval` and `nix build`";
      holds =
        has "scripts/task/boot-check.sh" "ALLOW_TCG"
        && has "scripts/task/boot-check.sh" ''[ ! -r /dev/kvm ]''
        && has "scripts/task/boot-check.sh" "no usable /dev/kvm"
        && has "scripts/task/boot-check.sh" "--self is for"
        && before "scripts/task/boot-check.sh" "/dev/kvm" ''status="$(nix eval''
        && before "scripts/task/boot-check.sh" "/dev/kvm" "nix build --no-link";
      detail = "boot-check.sh builds a VM without probing /dev/kvm first, or lost the ALLOW_TCG/--self overrides";
    };

    flake-check-memory-gated = {
      rule = "`nix flake check` is refused below 16 GiB: it evaluates every flake output in one process.";
      proof = "taskfiles/checks.yml (checks:flake)";
      holds =
        has "taskfiles/checks.yml" "MemTotal"
        && has "taskfiles/checks.yml" ''default "16384"'';
      detail = "checks:flake lost its MemTotal guard";
    };

    toml-through-a-tool = {
      rule = "TOML is edited through a format-aware tool, never by text substitution.";
      proof = "scripts/task/*.sh";
      holds =
        shellScripts
        |> lib.all (
          f: !(anyLine f (l: (l |> hasInfix "sed -i") && (l |> hasInfix ".toml")))
        );
      detail = "a script edits a .toml with sed -i";
    };

    agent-boundary-is-toon = let
      callers = shellScripts |> builtins.filter (p: has p "toon -");
      handReaders =
        callers
        |> builtins.filter (p: let
          t = read p;
        in
          hasInfix "cut -d'|'" t || hasInfix "awk -F'|'" t || hasInfix "IFS='|'" t);
      surfaces = [
        "scripts/task/q.sh"
        "scripts/task/selector-battery.toon"
        "scripts/task/selector-check.sh"
        "scripts/task/toon-surfaces.sh"
        "taskfiles/checks.yml"
        "taskfiles/ops.yml"
        ".agents/SCHEMA.md"
      ];
      missingSurfaces = surfaces |> builtins.filter (p: !(builtins.pathExists (root + "/${p}")));
    in {
      rule = "An agent's boundary is TOON in both directions: it reads a TOON document and it writes a TOON document, and the converter owns every quote, delimiter and `[n]` row count. JSON stays the linking layer a PROGRAM consumes (jq, a flake output, an API body) and TOML, YAML and Nix stay source of truth crossing in their own tool. Hand-writing JSON or YAML at the agent boundary is where tabs, quotes and counts get mangled, repeatedly; so the surface is compiled rather than typed — every agent-facing answer is encoded by `toon -e`, every agent-authored table is a `.toon` document that strict-decodes. There is no third path: a surface that concatenates its own output, or parses its own input with a hand-rolled reader, is the bug this rule names.";
      proof = "scripts/task/q.sh · scripts/task/selector-battery.toon · scripts/task/selector-check.sh · taskfiles/ops.yml (ops:q) · taskfiles/checks.yml (checks:selector, checks:toon, checks:toon:surfaces) · .agents/SCHEMA.md §Formats";
      holds =
        (callers != [])
        && (handReaders == [])
        && (missingSurfaces == [])
        && has "scripts/task/q.sh" "| toon -e"
        && has "scripts/task/q.sh" "toon -d"
        && has "scripts/task/q.sh" "need_toon"
        && has "scripts/task/selector-check.sh" "toon -d"
        && has "taskfiles/ops.yml" "ops:q"
        && has "taskfiles/checks.yml" "checks:selector"
        && has "taskfiles/checks.yml" "checks:toon"
        && has "taskfiles/checks.yml" "toon-surfaces.sh"
        && has ".agents/SCHEMA.md" "never becomes the record of machine state";
      detail =
        if handReaders != []
        then "a converter caller also splits a row by hand: ${handReaders |> lib.concatStringsSep ", "}"
        else if missingSurfaces != []
        then "a surface the proof names is gone: ${missingSurfaces |> lib.concatStringsSep ", "}"
        else "an agent-facing surface formats its own output or parses its own input instead of letting the converter cross the boundary; the `[n]`, the quoting and the delimiter drift one edit later.";
    };

    generated-not-tracked = {
      rule = "A generated artifact is a store path (`.#artifacts.docs`), never a tracked directory.";
      # Presence is not the failure mode — a local `nix build .#artifacts.docs` writes
      # docs/generated legitimately. Being *trackable* is: once the artifact is
      # not gitignored, a `git add -A` commits a copy that drifts.
      proof = ".gitignore + docs-site absence";
      holds =
        has ".gitignore" "docs/generated/"
        && !(root + "/docs-site" |> builtins.pathExists);
      detail = "docs/generated is not gitignored, or the retired docs-site/ renderer is back";
    };

    statix-advisory = {
      rule = "The default fix set is deadnix + alejandra; statix is reported, never auto-applied.";
      proof = "scripts/task/nix-fmt.sh";
      holds = has "scripts/task/nix-fmt.sh" ''TOOLS="deadnix,alejandra"'';
      detail = "nix-fmt.sh's default tool set changed";
    };

    negative-cache-disabled = {
      rule = "A cache check disables the 1 h negative narinfo cache, or a freshly warmed path reads as missing.";
      proof = "scripts/task/activate-host.sh";
      holds = has "scripts/task/activate-host.sh" "narinfo-cache-negative-ttl 0";
      detail = "activate-host.sh queries the cache without disabling the negative cache";
    };

    library-fetch-is-static = {
      rule = "The portable tool library (/Volumes/data/bin-*, appimages) is executed by NON-Nix machines — pentest targets, research boxes — which cannot relink a binary or install a matching libc, so a fetch only accepts a statically linked build and a dynamic asset is moved to `.rejected/` and fails the run. The judgment is `library-audit.sh --probe`, the one implementation of \"is this static\" shared by the audit and the fetcher, and every accepted fetch records provenance (sha256, repo, resolved tag, asset, date) in `.library.tsv` — the one fact a file cannot carry about itself.";
      proof = "scripts/task/library-fetch.sh · scripts/task/library-audit.sh (--probe)";
      holds =
        has "scripts/task/library-fetch.sh" "library-audit.sh\" --probe"
        && has "scripts/task/library-fetch.sh" ''"$linkage" != static''
        && !(has "scripts/task/library-fetch.sh" "allow-dynamic")
        && has "scripts/task/library-fetch.sh" ".library.tsv"
        && has "scripts/task/library-audit.sh" "--probe)";
      detail = "the fetcher stopped proving its download is static, grew an override, or stopped recording provenance";
    };

    library-crosses-the-wire = {
      rule = "The library is mirrored whole to BurgerNAS inside its scheduled uptime window, so a non-Nix machine pulls tools from the NAS without frieren being up: every bin-*/appimages directory is mirrored (`--delete`, the mirror is not an append-only attic) and `.rejected` is excluded because a dynamic binary is not library material. The destination is the **NFS export** (`/volume1/peachcable`, the only share DSM exports), not merely a directory on the NAS: a mirror written anywhere else is unreachable by the DietPi/Raspberry Pi clients that are its whole reason to exist, and one lane holds the real bytes while the legacy `/volume1/Shared Library/{bin-*,appimages}` paths are server-local symlinks to it.";
      proof = "hosts/frieren/infra-stack.nix (burgernas-library-sync)";
      holds =
        has "hosts/frieren/infra-stack.nix" "burgernas-library-sync"
        && has "hosts/frieren/infra-stack.nix" ''dirs="bin-x86 bin-aarch64 bin-script appimages"''
        && has "hosts/frieren/infra-stack.nix" ''DEST_PATH="/volume1/peachcable"''
        && has "hosts/frieren/infra-stack.nix" "--exclude '.rejected'";
      detail = "the NAS mirror lost a directory, kept rejected downloads, stopped deleting removed files, or drifted off the exported share into a path no NFS client can reach";
    };

    library-table-generated = {
      rule = "The release-built library is one table in `tools/library.nix`, rendered by `task data:library:update` into `library-fetch.sh` calls. No TOML, eget config or hand-written download line is tracked, and no second fetcher pushes the library on its own schedule — the NAS copy is the scheduled mirror.";
      proof = "tools/library.nix · taskfiles/data.yml";
      holds =
        filesWithSuffix "tools" ".toml"
        == []
        && has "taskfiles/data.yml" "tools/library.nix"
        && has "tools/library.nix" "library-fetch.sh";
      detail = "a TOML or a second fetcher is back under tools/, or the library task stopped rendering the table";
    };

    library-row-pins-its-arch = {
      rule = "Every library row names the substring that pins its asset per dir (`pick`), because eget does not filter by architecture: an aarch64 host fetched `starship-x86_64` once the arm token was missing, which is a binary the NAS can only fail to exec.";
      proof = "tools/library.nix rows that land in bin-aarch64/bin-x86";
      holds = unpinnedRows == [];
      detail = "rows with no pin for an arch dir: ${unpinnedRows |> lib.concatStringsSep ", "}";
    };

    library-content-is-not-scheduled = {
      rule = "A library on a network mount is pulled by a LAUNCH and by nothing else: no timer, no login job, no path unit watching for a fresh drop, and no unit may open an image to read a `.desktop` file, a version or an icon out of it. A stale cache is flushed and re-fetched on the next launch — never warmed because the library changed, because that turns one upgrade into a LAN-wide congestion event.";
      proof = "scripts/task/appimage-integrate.sh (deleted 2026-10-28) · the `appimage-launchers` user unit (login + hourly)";
      holds =
        scheduledLibraryExtractions
        == []
        && libraryPathWatchers == []
        && deletedLibraryIntegrators == [];
      detail =
        if deletedLibraryIntegrators != []
        then "the AppImage integrator is back: ${deletedLibraryIntegrators |> lib.concatStringsSep ", "} — it opened every image in /Volumes/data/appimages with unsquashfs/readelf on a timer. Measured 2026-10-28: 61 images, 50 CPU-seconds and a 673 MiB peak per hourly run on frieren; ~300 MB of NFS reads on the netbook inside four minutes of boot, on a Celeron over wifi."
        else "a scheduled unit names a script that extracts library content across a network mount: ${scheduledLibraryExtractions |> lib.concatStringsSep ", "}";
    };

    history-sync-is-one-server = {
      rule = "Shell history syncs to the one atuin server this tree declares, and that server stops accepting sign-ups once the account exists — an open registration on a history database is an account anyone who reaches the vhost can create.";
      proof = "modules/shell/atuin.nix · modules/services/atuin-server.nix · hosts/frieren/configuration.nix";
      holds =
        !(has "hosts/frieren/configuration.nix" "openRegistration = true")
        && has "modules/services/atuin-server.nix" "openRegistration"
        && !(has "modules/shell/atuin.nix" "api.atuin.sh");
      detail = "registration is open again, the server lost the option, or a client points at the public service";
    };

    one-history-widget = {
      rule = "Ctrl-R has one owner: with atuin enabled, fzf's history widget is disabled, so the key that searches history searches the synced history instead of whichever host's local file fzf found.";
      proof = "modules/shell/default.nix";
      holds = has "modules/shell/default.nix" ''fzf.historyWidget.command = ""'';
      detail = "fzf took Ctrl-R back from atuin";
    };

    pipe-operators-declared = {
      rule = "`|>` needs `pipe-operators` in experimental-features; the tree does not parse without it.";
      proof = "modules/global/global.nix";
      holds = has "modules/global/global.nix" "\"pipe-operators\"";
      detail = "modules/global/global.nix dropped pipe-operators";
    };

    # --- error classification (docs/issue-classes.md) -----------------------
    # The trust class cost the most: a substituter was listed and the key that
    # proves its signatures was not, so CI fetched 2722 paths, threw them away as
    # unsigned and rebuilt glibc, gcc and the agent stack until the runner died.
    # The pairing is read off the command that builds the quoted attribute.
    ci-substituter-keys = {
      rule = "A substituter CI lists is a substituter CI trusts: every `substituters =` line in the workflow has a matching `trusted-public-keys =` line, the numtide signature is among those keys, and the build command repeats the same set because cachix-action rewrites nix.conf after the install step.";
      proof = ".github/workflows/nixcachix.yml (tests/policies/run.sh replays the past mistake)";
      holds = ciKeyProblems (read ".github/workflows/nixcachix.yml") == [];
      detail = "a substituter is listed without its key, or the build command stopped repeating the key set: ${ciKeyProblems (read ".github/workflows/nixcachix.yml") |> lib.concatStringsSep "; "}";
    };

    issue-classes-have-one-home = {
      rule = "Every failure is classified before it is fixed, and the class comes from `docs/issue-classes.md`: the ledger reads the vocabulary from that page rather than keeping a second list, and the agent a CI failure is handed to is told the four classes.";
      proof = "docs/issue-classes.md · scripts/task/issue-ledger.sh · scripts/task/ci-fix-dispatch.sh";
      holds =
        has "scripts/task/issue-ledger.sh" "docs/issue-classes.md"
        && has "scripts/task/ci-fix-dispatch.sh" "docs/issue-classes.md"
        && (
          ["trust" "lint" "assert" "capacity"]
          |> lib.all (c: has "docs/issue-classes.md" "| `${c}` |")
        );
      detail = "a class list was copied into a script, or the page a dispatched agent is pointed at stopped naming the classes";
    };

    issue-ledger-accompanies-turns = {
      rule = "A turn that closed an issue leaves its classification behind: `xs-turn-post.sh` writes the same subject, source and outcome into the issue ledger with the class, so the record and the coordination log cannot disagree.";
      proof = "scripts/task/xs-turn-post.sh · scripts/task/issue-ledger.sh · taskfiles/agents.yml";
      holds =
        has "scripts/task/xs-turn-post.sh" "issue-ledger.sh"
        && has "scripts/task/issue-ledger.sh" "issue-ledger.jsonl"
        && has "taskfiles/agents.yml" "agents:ledger:check";
      detail = "a turn can land with no classified line beside it, so the ledger counts turns that were never diagnosed";
    };

    resolver-never-through-served-address = {
      rule = "A host that serves a tailnet resolver address must not resolve through it: tailscaled starts with `--accept-dns=false`, or a resolver outage becomes a dependency outage (host cannot look up its own peer) — the loop the dns-failover doc names.";
      proof = "hosts/delphi/configuration.nix and hosts/frieren/dns.nix set fleet.tailscale.acceptDns = false; modules/global/tailscale-policy.nix renders the tailscaled flag";
      holds =
        has "hosts/delphi/configuration.nix" "acceptDns = false"
        && has "hosts/frieren/dns.nix" "acceptDns = false"
        && has "modules/global/tailscale-policy.nix" "--accept-dns=";
      detail = "tailscaled would take MagicDNS from the tailnet resolver address the host itself serves";
    };

    dns-failover-blocklist-parity = {
      rule = "Both nodes answering the shared resolver address must apply the same blocklists — a failover that changes the answer set is visible to every client. The StevenBlack fakenews-gambling-porn list and the Disconnect tracking list are the fleet pair; each side's adblock config names both.";
      proof = "hosts/delphi/configuration.nix (crab-hole) · hosts/frieren/dns.nix (pihole)";
      holds =
        has "hosts/delphi/configuration.nix" "StevenBlack"
        && has "hosts/delphi/configuration.nix" "disconnect"
        && has "hosts/frieren/dns.nix" "StevenBlack"
        && has "hosts/frieren/dns.nix" "disconnect";
      detail = "one node would answer domains the other blocks — failover drift visible to clients";
    };

    warmed-set-is-inventory-derived = {
      rule = "The kernel-cache warming set is inventory opt-in: `hosts` is `filterAttrs (_: h: h.managed)` over the compiled inventory, never a second hostname list. The January drift incident — frieren omitted itself while warming every other host — is what the opt-in exists to prevent.";
      proof = "hosts/frieren/configuration.nix reads fleet.inventory through filterAttrs on `managed`";
      holds = has "hosts/frieren/configuration.nix" "host.managed";
      detail = "a copied hostname list would drift on the next host add, silently un-warming a host";
    };

    seeder-never-clones-over-notes = {
      rule = "A workspace seeder must never overwrite a checked-out notes repository: seeding is clone-if-absent plus fast-forward, and any local change (untracked or modified) in the target makes the run refuse. A vault is a repository, not a directory.";
      proof = "hosts/delphi/configuration.nix workspace-seed refuses to clone over an existing notes dir";
      holds = has "hosts/delphi/configuration.nix" "refusing to clone over it";
      detail = "a seeder that could clobber a dirty checkout would lose uncommitted vault notes";
    };

    site-prints-measured-closures = {
      rule = "The fleet site renders only measured closure figures: `closure-budgets.toml` is rewritten by `task dev:closure:budget:adopt` from a real `du`, and the closures page reads it. A GiB number typed into lib/aki-site.nix is a fact nobody measured — the retired attribution rollup (15.4 GiB exclusive) was unproducible and wrong within a week.";
      proof = "lib/aki-site.nix reads ../closure-budgets.toml · closure-budgets.toml carries baseline.measured_on";
      holds = has "lib/aki-site.nix" "closure-budgets.toml" && has "closure-budgets.toml" "measured_on";
      detail = "a typed byte split would render as if measured";
    };

    site-assets-are-files = {
      rule = "Site assets live as files under lib/site/, never as `''` literals inside lib/aki-site.nix: Nix cannot lint, format or syntax-check CSS/JS, and a stray quote inside a literal is a parse error at eval time. What stays in the module is data + interpolation only.";
      proof = "lib/aki-site.nix reads ./site/style.css, ./site/aki.js, ./site/kg.js";
      holds = has "lib/aki-site.nix" "./site/style.css" && has "lib/aki-site.nix" "./site/aki.js" && has "lib/aki-site.nix" "./site/kg.js";
      detail = "an inlined asset would drop the readFile and with it reviewable, checkable source";
    };

    side-effect-tasks-source-the-gate = {
      rule = "Each task in the fixed `gatedTasks` list (the wake, power-off and netbook/fleet deploy tasks: `infra:wol:eisen`, `infra:wol:host:eisen`, `infra:deploy:host:netbook`, `infra:apply:host:netbook`, `infra:apply:fleet`, `dev:qmd:sync:eisen`, `burgernas:wol`, `burgernas:poweroff`, `instabox:suspend`, `instabox:wake`) runs `scripts/task/lib/agent-gate.sh` as a cmd line naming itself. A power task not in the list is not covered until it is added. The wildcard `infra:deploy:host:*`, `infra:apply:host:*` and `infra:rebuild:*` are deliberately not gated: `infra:job:start` runs them with stdout and stderr piped to `tee`, which the gate reads as an agent, so gating them would break the operator's detached deploy; hermes deny globs are their only barrier. The gate refuses without a TTY, under `HERMES_SUPERVISED_CHILD` (exported by the hermes gateway unit, so every gateway, cron and A2A tool shell carries it), under `AGENT_SESSION` (the pane marker `scripts/task/panes-rebuild.sh`, freebuff-headless, freebuff-remote and agy-subagent export, so a pane agent with a pty is refused) and during quiet hours 02:30-05:30 (`AGENT_GATE_QUIET_OK=1` overrides the clock only). The scripts the tasks call gate themselves (`qmd-eisen-embed-sync.sh` through an inlined copy of the check, `deploy-netbook.sh` and `instabox.sh suspend` through the lib), so a direct `bash scripts/task/...` call is covered. The monthly `qmd-eisen-embed-sync` timer is exempt only through `AGENT_GATE_UNIT=qmd-eisen-embed-sync` in its unit Environment, honored while `AGENT_SESSION` and `HERMES_SUPERVISED_CHILD` are unset; an agent could set that variable itself, so hermes `approvals.deny` carries `*AGENT_GATE_UNIT=*`. A same-user raw magic-packet sender needs no script and no script guard stops it. A deleted gate line is how an agent wakes the gaming PC at night again; the runbook is docs/hermes-autonomy-runbook.md.";
      proof = "taskfiles/{infra,dev,burgernas,instabox}.yml task blocks for the gated list reference lib/agent-gate.sh · tests/agent-gate/run.sh";
      holds = ungatedTasks == [];
      detail = "gated tasks without the gate: ${ungatedTasks |> lib.concatStringsSep ", "}";
    };

    agents-never-told-to-wake = {
      rule = "Nothing an agent reads (skills, the hermes persona, task scripts) names `infra:wol`. An agent that finds eisen off reports it and asks the operator; a hint that names the wake task is an invitation to run it. Taskfiles and docs/ are human-facing and may name it. The runbook is docs/hermes-autonomy-runbook.md.";
      proof = ".agents/skills/** · modules/user/ai/hermes-persona/* (except config.yaml, which declares the deny rule) · scripts/task/** (except hermes-check.sh, which asserts it) contain no `infra:wol`";
      holds = wakeAdvice == [];
      detail = "files that advertise the wake task to an agent: ${wakeAdvice |> lib.concatStringsSep ", "}";
    };
  };

  ids = policies |> builtins.attrNames;
  citedIds = citations |> builtins.catAttrs "id" |> lib.unique;

  # The router's label set and its playbook rows, compared both ways: the gate
  # renders this — [[flake/policies.nix#router-labels-are-routed]].
  routerDir = root + "/.agents/skills/router";
  routerLabels =
    (routerDir + "/assets/labels.json")
    |> builtins.readFile
    |> builtins.fromJSON
    |> builtins.attrNames;
  routerRows =
    (routerDir + "/references/playbooks.md")
    |> builtins.readFile
    |> lib.splitString "\n"
    |> map (builtins.match "\\|[[:space:]]*`([a-z]+(-[a-z]+)*)`.*")
    |> builtins.filter (m: m != null)
    |> map builtins.head;
  routerMissing = routerLabels |> lib.subtractLists routerRows;
  routerOrphans = routerRows |> lib.subtractLists routerLabels;
  routerRepeated = routerRows |> lib.subtractLists (lib.unique routerRows);
  routerIssues =
    (routerMissing |> map (l: "label '${l}' has no row in references/playbooks.md"))
    ++ (routerOrphans |> map (s: "row '${s}' has no label in assets/labels.json"))
    ++ (routerRepeated |> lib.unique |> map (s: "'${s}' appears in more than one row"));
in {
  # The three predicates a fixture drives on text that is not the tree
  # (tests/policies/run.sh): the gate and its proof read one implementation.
  probes = {
    ciKeys = ciKeyProblems;
    secretsScript = secretsScriptProblems;
    budget = budgetReport;
    hostnameGates = hostnameGatedIn;
  };

  inherit
    policies
    citations
    normativeDocs
    ids
    citedIds
    ;

  router = {
    labels = routerLabels;
    rows = routerRows;
    missing = routerMissing;
    orphans = routerOrphans;
    repeated = routerRepeated;
    issues = routerIssues;
  };

  # --- the four classes, and the policies that hold each one --------------
  # `checks.policies` prints this table, so "which gate proves a trust failure"
  # is an output rather than a recollection. A class with no gate fails the
  # build: that is the prose-only case `correct` calls the last resort.
  # One binding, not four: a plain attrset is not recursive, so a sibling cannot refer to another
  # (`undefined variable` at eval), and `policyIds` is derived here from `policies` rather than borrowed.
  errorClasses = let
    gates = {
      "trust" = ["ci-substituter-keys"];
      "lint" = ["ci-doc-budget" "ci-task-graph" "nix-comments-are-pointers"];
      # Quoted because `assert` is a Nix keyword: the class name belongs to
      # docs/issue-classes.md, so the parser is the thing that gets worked around.
      "assert" = ["boot-gate-needs-kvm" "flake-check-memory-gated"];
      "capacity" = ["no-fleet-default"];
    };
    policyIds = policies |> builtins.attrNames;
    lineMatch = l: l |> builtins.match "\\| `([a-z]+)` \\|.*";
    declared =
      "docs/issue-classes.md"
      |> read
      |> lib.splitString "\n"
      |> map lineMatch
      |> builtins.filter (m: m != null)
      |> map builtins.head;
    required = ["trust" "lint" "assert" "capacity"];
  in {
    inherit gates declared;
    problems =
      lib.optional (declared != required)
      "docs/issue-classes.md declares [${declared |> lib.concatStringsSep ", "}]; the table here gates [trust, lint, assert, capacity]"
      ++ (
        gates
        |> builtins.attrNames
        |> builtins.filter (c: !(builtins.elem c declared))
        |> map (c: "gates.${c} is not a class docs/issue-classes.md declares")
      )
      ++ (
        gates
        |> builtins.attrNames
        |> lib.concatMap (
          c:
            gates.${c}
            |> builtins.filter (id: !(builtins.elem id policyIds))
            |> map (id: "gates.${c} names ${id}, which is not a policy id")
        )
      )
      ++ (
        required
        |> builtins.filter (c: gates.${c} == [])
        |> map (c: "class ${c} has no gate — a class with no policy is prose")
      );
    report =
      gates
      |> builtins.attrNames
      |> map (c: "class ${c}: ${gates.${c} |> builtins.length |> toString} gate(s) — ${gates.${c} |> lib.concatStringsSep ", "}");
  };

  # Both directions. A citation to an id that does not exist is a broken link
  # (Obsidian shows it greyed out); an id nobody cites is an invisible gate.
  danglingCitations =
    citations |> builtins.filter (c: !(ids |> builtins.elem c.id));
  uncitedPolicies =
    ids |> builtins.filter (id: !(citedIds |> builtins.elem id));

  # `HARD RULE` is this repo's own token for "this one is enforced, not
  # advised", so the convention is checkable without guessing at English: a
  # hard rule that carries no citation is exactly the bloat we are deleting.
  unenforcedHardRules = let
    scan = doc:
      doc
      |> read
      |> lib.splitString "\n"
      |> builtins.filter (l: (l |> hasInfix "HARD RULE") && !(l |> hasInfix "[[flake/policies.nix#"));
  in
    normativeDocs |> lib.concatMap (d: d |> scan |> map (l: "${d}: ${l |> lib.trim |> lib.removePrefix "#"}"));
}
