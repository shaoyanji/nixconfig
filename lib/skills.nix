# Skills as compiled data.
{lib}: let
  repoRoot = ../.agents/skills;
  runtimeRoot = ../modules/user/ai/skills;

  isDir = t: t == "directory";
  dirsOf = dir:
    if builtins.pathExists dir
    then
      dir
      |> builtins.readDir
      |> lib.filterAttrs (n: t: isDir t && !(lib.hasPrefix "." n))
      |> builtins.attrNames
    else [];
  repoDirs = dirsOf repoRoot;
  runtimeDirs = dirsOf runtimeRoot;
  dirs = lib.unique <| repoDirs ++ runtimeDirs;
  rootFor = name:
    if builtins.elem name runtimeDirs
    then runtimeRoot
    else repoRoot;
  relPathFor = name:
    if builtins.elem name runtimeDirs
    then "modules/user/ai/skills/${name}"
    else ".agents/skills/${name}";
  sourceKindFor = name:
    if builtins.elem name runtimeDirs
    then "runtime"
    else "repo";

  # --- small, total text helpers -------------------------------------------
  trimL = s:
    s
    |> builtins.match "[[:space:]]*(.*)"
    |> (m:
      if m == null
      then ""
      else m |> builtins.head);

  trim = s:
    s
    |> trimL
    |> builtins.match "(.*[^[:space:]])[[:space:]]*"
    |> (m:
      if m == null
      then ""
      else m |> builtins.head);

  unquote = s: let
    dq = s |> builtins.match "\"(.*)\"";
    sq = s |> builtins.match "'(.*)'";
  in
    if dq != null
    then dq |> builtins.head
    else if sq != null
    then sq |> builtins.head
    else s;

  # `[linux, macos]` -> ["linux" "macos"]; a bare scalar -> [scalar].
  parseList = v: let
    s = v |> trim;
    m = s |> builtins.match "[[](.*)[]]";
  in
    if s == ""
    then []
    else if m == null
    then [(s |> unquote)]
    else
      m
      |> builtins.head
      |> lib.splitString ","
      |> map (x: x |> trim |> unquote)
      |> lib.filter (x: x != "");

  takeUntil = pred: xs: let
    go = acc: rest:
      if rest == []
      then acc
      else if rest |> builtins.head |> pred
      then acc
      else go (acc ++ [(rest |> builtins.head)]) (rest |> builtins.tail);
  in
    go [] xs;

  dropN = n: xs:
    if n <= 0 || xs == []
    then xs
    else xs |> builtins.tail |> dropN (n - 1);

  # Convention: .agents/SCHEMA.md §4.6; policy half: [[flake/policies.nix#skills-cite-truth]].
  truthRoots = ["modules/" "hosts/" "flake/" "lib/" "taskfiles/" "scripts/"];
  truthRefsOf = lines:
    lines
    |> lib.concatMap (
      l:
        l
        |> builtins.split "`([^`]*)`"
        |> lib.filter builtins.isList
        |> map builtins.head
        |> lib.filter (t: truthRoots |> lib.any (pre: lib.hasPrefix pre t))
    );
  truthBrokenOf = refs:
    refs
    |> lib.filter (t: !(../. + "/${t |> lib.splitString "#" |> builtins.head}" |> builtins.pathExists));

  # --- frontmatter ----------------------------------------------------------
  # The schema is deliberately a *subset* of YAML: `key: value` lines between
  # the first two `---` fences, optional indentation, no nested mappings.
  stripComment = value: let
    wrapped = builtins.match ''("([^"\\]|\\.)*"|'([^']|'{2})*'|[[][^]]*[]])([[:space:]]+#.*)?'' value;
  in
    if wrapped != null
    then builtins.head wrapped
    else if lib.hasPrefix "#" value
    then ""
    else builtins.head (builtins.split "[[:space:]]+#" value);

  parse = text: let
    lines = text |> lib.splitString "\n";
    fm = lines |> dropN 1 |> takeUntil (l: (l |> trim) == "---");
    fields =
      fm
      |> lib.foldl' (
        acc: line: let
          t = line |> trim;
          m = t |> builtins.match "([A-Za-z0-9_-]+):[[:space:]]*(.*)";
        in
          if m == null
          then acc
          else acc // {"${m |> builtins.head}" = stripComment (builtins.elemAt m 1);}
      ) {};
    body = lines |> dropN (fm |> builtins.length |> (n: n + 2));
    bodyFirst =
      (
        (body |> takeUntil (l: l |> trim |> lib.hasPrefix "# ") |> lib.filter (l: (l |> trim) != ""))
        ++ (body |> lib.filter (l: (l |> trim) != ""))
        ++ [""]
      )
      |> builtins.head;
    fenced = (builtins.head lines |> trim) == "---" && builtins.length fm + 2 <= builtins.length lines;
  in {inherit fields body bodyFirst lines fenced;};

  readSkill = name: let
    text = (rootFor name) + "/${name}/SKILL.md" |> builtins.readFile;
    p = text |> parse;
    declared = (p.fields.name or "") |> trim |> unquote;
    description = (p.fields.description or "") |> trim |> unquote;
    version = (p.fields.version or "0.0.0") |> trim |> unquote;
    tags = (p.fields.tags or "") |> parseList;
    platforms = (p.fields.platforms or "") |> parseList;
    related = (p.fields.related_skills or "") |> parseList;
    lineCount = p.lines |> builtins.length;
    truthLines = p.body |> lib.filter (l: (l |> trim) |> lib.hasPrefix "Truth:");
    truthRefs = truthRefsOf truthLines;
    truthBroken = truthBrokenOf truthRefs;
  in {
    inherit name description version tags related lineCount;
    platforms =
      if platforms == []
      then ["linux"]
      else platforms;
    # The parsed body lines (`p.body`), for a gate that has to read the markdown
    # itself — currently the task-mirror check. `index` does not project it.
    inherit (p) body fenced;
    declaredName = declared;
    path = relPathFor name;
    source = sourceKindFor name;
    bodyHeading = p.bodyFirst |> trim;
    inherit truthLines truthRefs truthBroken;
    truthCitesPolicy = truthLines |> lib.any (l: l |> lib.hasInfix "[[flake/policies.nix#");
    # Soft: the schema says these are optional with defaults.
    missing =
      lib.optional (version == "0.0.0") "version"
      ++ lib.optional (platforms == []) "platforms"
      ++ lib.optional (tags == []) "tags";
  };

  skills =
    dirs
    |> map (n: {
      name = n;
      value = n |> readSkill;
    })
    |> builtins.listToAttrs;

  issueFor = s:
    lib.optional (!s.fenced) "frontmatter: expected opening and closing --- fences"
    ++ lib.optional (s.declaredName != s.name)
    "name: '${s.declaredName}' does not match directory '${s.name}' (agent discovery uses the directory)"
    ++ lib.optional (s.declaredName == "")
    "name: missing"
    ++ lib.optional (s.description == "")
    "description: missing"
    ++ lib.optional (builtins.elem s.name s.related) "related_skills: cannot link to itself"
    ++ (s.related |> lib.filter (name: !(builtins.elem name dirs)) |> map (name: "related_skills: unknown skill '${name}'"))
    ++ lib.optional ((s.description |> builtins.stringLength) > 240)
    "description: ${s.description |> builtins.stringLength |> toString} chars > 240 (it is a routing hint, not a summary)"
    ++ lib.optional ((s.description |> builtins.stringLength) < 10 && s.description != "")
    "description: too short to route on"
    ++ lib.optional (s.lineCount > 400)
    "body: ${s.lineCount |> toString} lines > 400 (move detail to docs/ and keep the skill a router)"
    ++ lib.optional (!(s.bodyHeading |> lib.hasPrefix "# "))
    "body: does not start with a level-1 heading"
    ++ lib.optional (s.truthLines == [])
    "body: no `Truth:` line (SCHEMA §4.6 — prose cites truth, never becomes it)"
    ++ lib.optional (s.truthLines != [] && s.truthRefs == [] && !s.truthCitesPolicy)
    "Truth: line names no repo path under modules/, hosts/, flake/, lib/, taskfiles/, scripts/ and no [[flake/policies.nix#id]] citation"
    ++ map (t: "Truth: `${t}` does not resolve to a tracked path") s.truthBroken;

  issues = dirs |> lib.concatMap (n: skills.${n} |> issueFor |> map (m: "${n}: ${m}"));
  warnings = dirs |> lib.concatMap (n: skills.${n}.missing |> map (f: "${n}: missing optional frontmatter '${f}' (defaults applied)"));

  byTag =
    dirs
    |> lib.foldl' (
      acc: n:
        skills.${n}.tags
        |> lib.foldl' (a: t: a // {"${t}" = (a."${t}" or []) ++ [n];}) acc
    ) {};

  index = {
    schemaVersion = 1;
    generatedBy = "lib/skills.nix";
    count = dirs |> builtins.length;
    skills =
      skills
      |> lib.mapAttrs (_: s: {
        inherit (s) description version tags platforms lineCount path source;
      });
    inherit byTag;
  };
in {
  inherit skills index byTag issues warnings;
  ok = issues == [];
  strictOk = issues == [] && warnings == [];
}
