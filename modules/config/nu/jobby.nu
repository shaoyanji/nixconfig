# ============================================================================
# jobby.nu — Resume, CV, and cover letter workflows (nixconfig-integrated)
# ============================================================================

# A4 dimensions in points (72 DPI)
const A4_WIDTH = 595
const A4_HEIGHT = 842

# Conversion factors
const CM_TO_POINTS = 28.35 # 72 / 2.54

# Fallback gist URLs (canonical copies live in nixconfig/lib/matt/)
const RESUME_JSON_URL = "https://gist.githubusercontent.com/shaoyanji/b7b844737e6469c9160bf41aa8970068/raw/resume.json"
const FLAKE_URL = "https://gist.githubusercontent.com/shaoyanji/98577da48a92cc6ed9dc3a888cbdb177/raw/flake.nix.cv"
const SIGNATURE_URL = "https://res.cloudinary.com/de1eajx01/image/upload/v1765739484/qa7exxxy8xvzzkmjgyxn.png"
const TEMPLATES = {
  typst_cv: "https://gist.githubusercontent.com/shaoyanji/971a57b292397d417aafabbe3b2cd32b/raw/Ji_Matt_CV.typ"
  typst_standalone: "https://gist.githubusercontent.com/shaoyanji/83828d5a6cf022478dc4b898ac9e7601/raw/standalone-cv.typ"
  lebenslauf_json: "https://gist.githubusercontent.com/shaoyanji/541b117a49173c4ba8c23b5d126b1fd1/raw/lebenslauf.json"
  coverletter_typst: "https://gist.githubusercontent.com/shaoyanji/42dde105818fb25907b9e169636e4aa3/raw/coverletter_template.typ"
}

const FONTS = {
  regular: "JetBrainsMonoNFM-Regular"
  bold: "JetBrainsMonoNFM-Bold"
  fallback: "Courier"
}

# ============================================================================
# HELPER FUNCTIONS
# ============================================================================

def _jobby_nixconfig_root [] {
  [
    ($env.NIXCONFIG_DIR? | default "")
    $"($env.HOME)/Documents/nixconfig"
    $"($env.HOME)/nixconfig"
    $"($env.HOME)/repos/nixconfig"
    $"($env.HOME)/code/nixconfig"
    "/Volumes/data/projects/nixconfig"
    "/srv/data/projects/nixconfig"
  ]
  | where {|p| ($p != "") and ($"($p)/flake.nix" | path exists) }
  | get -o 0
}

def _jobby_open_pdf [path: string] {
  if not ($path | path exists) {
    error make { msg: $"PDF not found: ($path)" }
  }
  if (which mupdf | is-not-empty) {
    ^mupdf $path
  } else if (which xdg-open | is-not-empty) {
    ^xdg-open $path
  } else if (which open | is-not-empty) {
    ^open $path
  } else {
    print $"Rendered PDF: ($path | path expand)"
  }
}

def _has_resume_json [filename: string = "resume.json"]: nothing -> bool {
  ($filename | path exists)
}

def _safe_http_get [url: string, fallback_msg: string = "Failed to fetch resource"]: nothing -> any {
  try {
    http get $url
  } catch {
    error make { msg: $"($fallback_msg): ($url)" }
  }
}

def _safe_save [data: any, path: string, --force(-f)]: nothing -> nothing {
  try {
    if $force {
      $data | save -f $path
    } else {
      $data | save $path
    }
  } catch {
    error make { msg: $"Failed to save ($path)" }
  }
}

# ============================================================================
# CORE & NIXCONFIG RESUME COMMANDS
# ============================================================================

def _jobby_appflow_resume [lang: string = "en"] {
  let cfg_dir = ($env.APPFLOW_CONFIG? | default $"($env.HOME)/.config/appflow")
  if $lang == "de" {
    let p = ($env.APPFLOW_LEBENSLAUF? | default $"($cfg_dir)/lebenslauf.json")
    if ($p | path exists) { $p } else { null }
  } else {
    let p = ($env.APPFLOW_RESUME? | default $"($cfg_dir)/resume.json")
    if ($p | path exists) { $p } else { null }
  }
}

# Import resume JSON from local cache, private AppFlow resume, canonical nixconfig lib/matt/, or gist
export def "jobby importjson" [
  --lang: string = "en" # "en" (resume.json) or "de" (lebenslauf.json)
  --from-gist # force fetching from GitHub gist instead of local files
]: nothing -> record {
  let filename = if $lang == "de" { "lebenslauf.json" } else { "resume.json" }
  if (not $from_gist) and (_has_resume_json $filename) {
    print -e $"using local ($filename)"
    return (open $filename)
  }

  let private_copy = (_jobby_appflow_resume $lang)
  if (not $from_gist) and ($private_copy != null) {
    print -e $"using private ($private_copy)"
    cp $private_copy $filename
    return (open $filename)
  }

  let repo = (_jobby_nixconfig_root)
  let repo_file = if $lang == "de" { "lebenslauf.json" } else { "resume.cv.json" }
  let canonical = if $repo != null { $"($repo)/lib/matt/($repo_file)" } else { "" }
  if (not $from_gist) and ($canonical != "") and ($canonical | path exists) {
    print -e $"using public repo projection ($canonical) — set APPFLOW_RESUME for full private contact details"
    cp $canonical $filename
    return (open $filename)
  }

  let url = if $lang == "de" { $TEMPLATES.lebenslauf_json } else { $RESUME_JSON_URL }
  let fetched = (_safe_http_get $url $"Failed to fetch ($filename)")
  let text = if ($fetched | describe | str starts-with "string") { $fetched } else { $fetched | to json -i 2 }
  _safe_save --force $text $filename
  open $filename
}

# Inspect the canonical nixconfig resume as structured Nushell data
export def "jobby resume show" [
  --lang: string = "en" # "en" or "de"
  --section: string = "" # optional section: basics, work, skills, projects, education, languages
] {
  let repo = (_jobby_nixconfig_root)
  let local_name = if $lang == "de" { "lebenslauf.json" } else { "resume.json" }
  let repo_name = if $lang == "de" { "lebenslauf.json" } else { "resume.cv.json" }
  let path = if (_has_resume_json $local_name) {
    $local_name
  } else if $repo != null and ($"($repo)/lib/matt/($repo_name)" | path exists) {
    $"($repo)/lib/matt/($repo_name)"
  } else {
    error make { msg: $"Could not find ($local_name) in current dir or ($repo_name) in nixconfig/lib/matt/" }
  }
  let cv = (open $path)
  if $section == "" {
    $cv
  } else {
    let val = ($cv | get -o $section)
    if $val == null {
      error make { msg: $"Unknown resume section '($section)'. Available: ($cv | columns | str join ', ')" }
    }
    $val
  }
}

# Edit canonical nixconfig CV JSON in $EDITOR and validate JSON syntax on exit
export def "jobby resume edit" [
  --lang: string = "en" # "en" (resume.cv.json) or "de" (lebenslauf.json)
] {
  let repo = (_jobby_nixconfig_root)
  if $repo == null {
    error make { msg: "Could not locate nixconfig repo (set NIXCONFIG_DIR)" }
  }
  let filename = if $lang == "de" { "lebenslauf.json" } else { "resume.cv.json" }
  let target = $"($repo)/lib/matt/($filename)"
  if not ($target | path exists) {
    error make { msg: $"Canonical resume not found: ($target)" }
  }
  let editor = ($env.EDITOR? | default "nvim")
  ^$editor $target
  try {
    let parsed = (open $target)
    print $"Valid JSON: ($target) — sections: ($parsed | columns | str join ', ')"
  } catch {|err|
    error make { msg: $"JSON validation failed for ($target): ($err.msg)" }
  }
}

# Build canonical Typst CV PDFs via nixconfig (.#sites.matt-site)
export def "jobby resume build" [
  --open # open the built English CV PDF after building
] {
  let repo = (_jobby_nixconfig_root)
  if $repo == null {
    error make { msg: "Could not locate nixconfig repo (set NIXCONFIG_DIR)" }
  }
  print $"Building canonical CVs from ($repo)#sites.matt-site -> /tmp/matt-site"
  ^nix build --builders "" --out-link /tmp/matt-site $"($repo)#sites.matt-site"
  let pdfs = (glob /tmp/matt-site/**/*.pdf | sort)
  print $"Built ($pdfs | length) PDFs:"
  for p in $pdfs { print $"  ($p)" }
  if $open and ($pdfs | is-not-empty) {
    _jobby_open_pdf ($pdfs | first)
  }
  $pdfs
}

# Run nixconfig CV ATS, parity, and link gates
export def "jobby resume check" [] {
  let repo = (_jobby_nixconfig_root)
  if $repo == null {
    error make { msg: "Could not locate nixconfig repo (set NIXCONFIG_DIR)" }
  }
  do {
    cd $repo
    ^task checks:site:links
    ^task checks:cv:ats:test
  }
}

# ============================================================================
# PDF GENERATION - GHOSTSCRIPT (json2pdf)
# ============================================================================

def _ps_wrap [text: string, width: int = 86]: nothing -> list<string> {
  let words = ($text | str trim | split row -r '\s+' | where {|w| $w != "" })
  if ($words | is-empty) { return [""] }
  mut out = []
  mut cur = ""
  for w in $words {
    if $cur == "" {
      $cur = $w
    } else if (($cur | str length) + 1 + ($w | str length)) <= $width {
      $cur = $"($cur) ($w)"
    } else {
      $out = ($out | append $cur)
      $cur = $w
    }
  }
  if $cur != "" {
    $out = ($out | append $cur)
  }
  $out
}

export def "jobby json2pdf" []: nothing -> nothing {
  let cv = (jobby importjson)
  let fontsize = 24
  let gr = (1 + (5 | math sqrt)) / 2
  let fibfont = {|s: int| ($fontsize / ($gr ** $s)) | into int }
  let ps_escape = {|s| ($s | into string | str replace --all '\' '\\' | str replace --all '(' '\(' | str replace --all ')' '\)') }

  let h1 = (do $fibfont 0)
  let h2 = (do $fibfont 1)
  let body = (do $fibfont 2)

  mut lines = [
    "%!PS-Adobe-3.0"
    $"50 ($A4_HEIGHT - 50) moveto"
    $"/Helvetica-Bold ($h1) selectfont"
    $"\((do $ps_escape ($cv.basics.name? | default ''))\) show"
  ]

  let loc = ($cv.basics.location? | default {})
  let contact = [
    ($cv.basics.phone? | default "")
    ($cv.basics.email? | default "")
    ($loc.address? | default "")
    ($loc.city? | default "")
    $"($loc.countryCode? | default '') ($loc.postalCode? | default '')"
  ] | where {|x| ($x | str trim) != "" } | str join " | "

  mut y = $A4_HEIGHT - 78
  for cline in (_ps_wrap $contact 86) {
    $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica ($body) selectfont", $"\((do $ps_escape $cline)\) show"])
    $y = $y - 12
  }
  $y = $y - 16

  # Work experience (title, dates, highlights)
  let work = ($cv.work? | default [])
  if ($work | is-not-empty) {
    $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica-Bold ($h2) selectfont", "(Work Experience) show"])
    $y = $y - 18
    for job in $work {
      let dates = $"($job.startDate? | default '') - ($job.endDate? | default 'Present')"
      let heading = $"($job.name? | default '') — ($job.position? | default '') [($dates)]"
      for wline in (_ps_wrap $heading 82) {
        if $y < 60 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
        $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica-Bold ($body) selectfont", $"\((do $ps_escape $wline)\) show"])
        $y = $y - 13
      }
      for hl in ($job.highlights? | default []) {
        let wrapped = (_ps_wrap $"- ($hl)" 82)
        for hline in $wrapped {
          if $y < 60 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
          $lines = ($lines ++ [$"62 ($y) moveto", $"/Helvetica ($body) selectfont", $"\((do $ps_escape $hline)\) show"])
          $y = $y - 12
        }
      }
      $y = $y - 4
    }
  }

  # Projects
  let projects = ($cv.projects? | default [])
  if ($projects | is-not-empty) {
    if $y < 90 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
    $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica-Bold ($h2) selectfont", "(Projects) show"])
    $y = $y - 18
    for proj in $projects {
      let heading = $"($proj.name? | default '') — ($proj.description? | default '')"
      for pline in (_ps_wrap $heading 82) {
        if $y < 60 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
        $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica-Bold ($body) selectfont", $"\((do $ps_escape $pline)\) show"])
        $y = $y - 13
      }
      for hl in ($proj.highlights? | default []) {
        for hline in (_ps_wrap $"- ($hl)" 82) {
          if $y < 60 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
          $lines = ($lines ++ [$"62 ($y) moveto", $"/Helvetica ($body) selectfont", $"\((do $ps_escape $hline)\) show"])
          $y = $y - 12
        }
      }
      $y = $y - 4
    }
  }

  # Education
  let education = ($cv.education? | default [])
  if ($education | is-not-empty) {
    if $y < 90 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
    $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica-Bold ($h2) selectfont", "(Education) show"])
    $y = $y - 18
    for edu in $education {
      let line = $"($edu.institution? | default '') — ($edu.studyType? | default '') ($edu.area? | default '') [($edu.startDate? | default '') - ($edu.endDate? | default '')]"
      for eline in (_ps_wrap $line 86) {
        if $y < 60 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
        $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica ($body) selectfont", $"\((do $ps_escape $eline)\) show"])
        $y = $y - 13
      }
    }
  }

  # Skills & Languages
  let skills = ($cv.skills? | default [])
  if ($skills | is-not-empty) {
    if $y < 90 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
    $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica-Bold ($h2) selectfont", "(Skills) show"])
    $y = $y - 18
    for sk in $skills {
      let kw = (($sk.keywords? | default []) | str join ", ")
      for sline in (_ps_wrap $"($sk.name? | default ''): ($kw)" 86) {
        if $y < 60 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
        $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica ($body) selectfont", $"\((do $ps_escape $sline)\) show"])
        $y = $y - 12
      }
    }
  }

  let languages = ($cv.languages? | default [])
  if ($languages | is-not-empty) {
    if $y < 80 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
    $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica-Bold ($h2) selectfont", "(Languages) show"])
    $y = $y - 18
    let lang_line = ($languages | each {|l| $"($l.language? | default '') [($l.fluency? | default '')]" } | str join ", ")
    for lline in (_ps_wrap $lang_line 86) {
      if $y < 60 { $lines = ($lines ++ ["showpage"]); $y = $A4_HEIGHT - 50 }
      $lines = ($lines ++ [$"50 ($y) moveto", $"/Helvetica ($body) selectfont", $"\((do $ps_escape $lline)\) show"])
      $y = $y - 12
    }
  }

  $lines = ($lines ++ ["showpage"])
  $lines | str join "\n" | ^ps2pdf - resume.pdf
}

# ============================================================================
# TYPST RESUME GENERATION
# ============================================================================

export def "jobby resume typix" []: nothing -> nothing {
  let flake = (_safe_http_get $FLAKE_URL "Failed to fetch flake.nix")
  let template = (_safe_http_get $TEMPLATES.typst_cv "Failed to fetch Typst template")

  jobby importjson | ignore
  _safe_save --force $flake "flake.nix"
  _safe_save --force $template "Ji_Matt_CV.typ"

  ^nix run .#build
}

export def "jobby resume typst" []: nothing -> nothing {
  let template = (_safe_http_get $TEMPLATES.typst_standalone "Failed to fetch standalone template")

  jobby importjson | ignore
  _safe_save --force $template "Ji_Matt_CV.typ"

  # Fetch and save web resources declared in Ji_Matt_CV.typ
  let resources = (
    ^typst query --input prequery-fallback=true --field value Ji_Matt_CV.typ '<web-resource>'
    | complete
  )
  if $resources.exit_code == 0 and ($resources.stdout | str trim) != "" {
    $resources.stdout
    | from json
    | each {|x|
      let data = (_safe_http_get $x.url $"Failed to fetch resource ($x.path)")
      _safe_save --force $data $x.path
    }
    | ignore
  }

  ^typst compile Ji_Matt_CV.typ
}

# Translate English resume.json to German, then compile
export def "jobby deutsch" []: nothing -> nothing {
  let cv = (jobby importjson)
  let template = (_safe_http_get $TEMPLATES.typst_standalone "Failed to fetch standalone template")

  def t [s?: string]: nothing -> string {
    if $s == null or ($s | str trim | str length) == 0 { return ($s | default "") }
    $s | ^trans -brief :de | str trim
  }

  def tl [items?: list]: nothing -> list {
    ($items | default []) | each {|item| t $item }
  }

  let skills_de = ($cv.skills? | default []) | each {|skill|
    {
      name: (t ($skill.name?))
      keywords: (tl ($skill.keywords?))
      level: ($skill.level? | default "")
    }
  }

  let work_de = ($cv.work? | default []) | each {|job|
    $job
    | upsert name (t ($job.name?))
    | upsert position (t ($job.position?))
    | upsert summary (t ($job.summary?))
    | upsert highlights (tl ($job.highlights?))
  }

  let projects_de = ($cv.projects? | default []) | each {|proj|
    $proj
    | upsert name (t ($proj.name?))
    | upsert description (t ($proj.description?))
    | upsert entity (t ($proj.entity?))
    | upsert highlights (tl ($proj.highlights?))
  }

  let education_de = ($cv.education? | default []) | each {|school|
    $school
    | upsert institution (t ($school.institution?))
    | upsert studyType (t ($school.studyType?))
    | upsert courses (tl ($school.courses?))
  }

  let languages_de = ($cv.languages? | default []) | each {|lang|
    let l = ($lang.language? | default "")
    let f = ($lang.fluency? | default "")
    {
      language: (if $l == "English" { "Englisch" } else if $l == "German" { "Deutsch" } else { t $l })
      fluency: (if $f == "Native speaker" { "Muttersprache" } else if $f == "Fluent" { "Fließend" } else { t $f })
    }
  }

  mut cv_de = (
    $cv
    | upsert basics.label (t ($cv.basics.label?))
    | upsert basics.summary (t ($cv.basics.summary?))
    | upsert skills $skills_de
    | upsert work $work_de
    | upsert projects $projects_de
    | upsert education $education_de
    | upsert languages $languages_de
    | upsert meta { language: "de" }
  )
  if ($cv.basics.altLabels? != null) {
    $cv_de = ($cv_de | upsert basics.altLabels (tl $cv.basics.altLabels))
  }

  _safe_save --force ($cv_de | to json -i 2) "lebenslauf.json"
  _safe_save --force $template "Ji_Matt_CV.typ"

  let resources = (
    ^typst query --input json=lebenslauf.json --input prequery-fallback=true --field value Ji_Matt_CV.typ '<web-resource>'
    | complete
  )
  if $resources.exit_code == 0 and ($resources.stdout | str trim) != "" {
    $resources.stdout
    | from json
    | each {|x|
      let data = (_safe_http_get $x.url $"Failed to fetch resource ($x.path)")
      _safe_save --force $data $x.path
    }
    | ignore
  }

  ^typst compile --input json=lebenslauf.json Ji_Matt_CV.typ
}

# ============================================================================
# COVER LETTER FUNCTIONS
# ============================================================================

def _coverletter_render_typst [
  cv: record
  company_name: string
  company_dept: string
  company_loc: string
  subject: string
  body: string
] {
  let sig_local = "coverletter_signature.png"
  if not ($sig_local | path exists) {
    _safe_http_get $SIGNATURE_URL "Failed to fetch signature" | save -f $sig_local
  }
  let template = (_safe_http_get $TEMPLATES.coverletter_typst "Failed to fetch cover letter template")
  _safe_save --force $template "coverletter_template.typ"

  let loc = ($cv.basics.location? | default {})
  let args = [
    "--input", $"name=($cv.basics.name? | default '')"
    "--input", $"address=($loc.address? | default '')"
    "--input", $"code=($loc.countryCode? | default '') ($loc.postalCode? | default '')"
    "--input", $"phone=($cv.basics.phone? | default '')"
    "--input", $"email=($cv.basics.email? | default '')"
    "--input", $"company=($company_name)"
    "--input", $"dept=($company_dept)"
    "--input", $"loc=($company_loc)"
    "--input", $"city=($loc.city? | default '')"
    "--input", $"subject=($subject)"
    "--input", $"body=($body)"
    "--input", $"sig=($sig_local)"
    "coverletter_template.typ"
    "Ji_Matt_Cover_Letter.pdf"
  ]
  ^typst compile ...$args
}

def _jobby_redact_for_llm [cv: record]: nothing -> record {
  let basics = ($cv | get -o basics | default {} | reject -o email phone location)
  $cv | upsert basics $basics
}

# Generate cover letter via LLM + Typst template (with signature)
export def "jobby coverletter source" []: nothing -> nothing {
  let cv = (jobby importjson)
  let cv_llm = (_jobby_redact_for_llm $cv)
  let prompt = "Write a job cover letter in German. Compose a brief and impactful cover letter based on the provided job description and resume. The letter should be no longer than three paragraphs and should be written in a professional, yet conversational tone. Avoid using any placeholders, and ensure that the letter flows naturally and is tailored to the job. Introduce the candidate succinctly, aligning their career objectives with the role. Highlight relevant skills and experiences from the resume that directly match the job's demands, using specific examples. Conclude with a strong statement of fit. Format into paragraphs without greeting or signature."

  let job_desc = (input "Job Description> ")
  let company_name = (input "Company name> ")
  let company_dept = (input "Department/HR> ")
  let company_loc = (input "Company location (city)> ")
  let subject = (input -d 'Bewerbung als ...' "Subject line> ")

  let cover_letter_text = (llm $"($prompt)\n\nResume:\n($cv_llm | to json)\n\nJob Description:\n($job_desc)" | ^fmt -w 72)

  _coverletter_render_typst $cv $company_name $company_dept $company_loc $subject $cover_letter_text
  jobby coverletter render
}

# Re-generate cover letter with edited body text
export def "jobby coverletter edit" []: nothing -> nothing {
  let body = (^gum write --placeholder "Write or paste cover letter body...")
  let cv = (jobby importjson)
  let company_name = (input "Company name> ")
  let subject = (input -d 'Bewerbung als ...' "Subject line> ")

  _coverletter_render_typst $cv $company_name "Personalabteilung" "" $subject $body
  jobby coverletter render
}

export def "jobby coverletter render" []: nothing -> nothing {
  _jobby_open_pdf "Ji_Matt_Cover_Letter.pdf"
}

export def "jobby coverletter" []: nothing -> nothing {
  jobby coverletter source
}

# Legacy pdfcpu-based cover letter
export def "jobby coverletter pdfcpu" []: nothing -> nothing {
  let cv = (jobby importjson)
  let font_size = 10
  let margin_left_cm = 2.5
  let margin_right_cm = 2

  let lm = ($margin_left_cm * $CM_TO_POINTS)
  let rm = ($margin_right_cm * $CM_TO_POINTS)

  let prompt = "Write a concise German cover letter (max 3 paragraphs, no greeting or signature, no placeholders) tailored to the job description and resume."

  let loc = ($cv.basics.location? | default {})
  let contact_lines = [
    ($cv.basics.name? | default "")
    ($loc.address? | default "")
    $"($loc.countryCode? | default '') ($loc.postalCode? | default '')"
    ($cv.basics.phone? | default "")
    ($cv.basics.email? | default "")
  ] | str join "\n"

  let email_x = ($A4_WIDTH - $rm - (($cv.basics.email? | default "" | str length) * 12 * 0.5))
  let email_y = ($A4_HEIGHT - 5 * $font_size)

  let job_desc = (input "Job Description> ")
  let cv_llm = (_jobby_redact_for_llm $cv)
  let cover_letter_text = (llm $"($prompt)\n\nResume:\n($cv_llm | to json)\n\nJob Description:\n($job_desc)" | ^fmt -w 72)

  let spec = {
    paper: "A4"
    pages: {
      "1": {
        content: {
          text: [
            {
              font: { name: $FONTS.regular, size: $font_size }
              value: $contact_lines
              pos: [$email_x $email_y]
            }
            {
              font: { name: $FONTS.regular, size: $font_size }
              value: $"Freiburg, (date now | format date '%d.%m.%Y')"
              pos: [$lm ($A4_HEIGHT - 8 * $font_size)]
            }
            {
              font: { name: $FONTS.regular, size: $font_size }
              value: (input -d '\n\n\n' "Address> ")
              pos: [$lm ($A4_HEIGHT - 12 * $font_size)]
            }
            {
              font: { name: $FONTS.bold, size: $font_size }
              value: (input -d 'Betreff: Bewerbung' "Subject> ")
              pos: [$lm ($A4_HEIGHT - 14 * $font_size)]
            }
            {
              font: { name: $FONTS.regular, size: $font_size }
              value: $"Sehr geehrte Damen und Herren,\n\n($cover_letter_text)"
              pos: [$lm (14 * $font_size)]
            }
            {
              font: { name: $FONTS.regular, size: $font_size }
              value: "Mit freundlichen Grüßen,\n\n\n\nMatt Ji"
              pos: [$lm (2 * $font_size)]
            }
          ]
          image: [
            {
              src: $SIGNATURE_URL
              pos: [$lm (4 * $font_size)]
            }
          ]
        }
      }
    }
  }
  _safe_save --force ($spec | to json -i 2) "pdfcpu.json"

  ^pdfcpu create pdfcpu.json Ji_Matt_Cover_Letter.pdf
  jobby coverletter render
}

export def "jobby coverletter compile" []: nothing -> nothing {
  ^pdfcpu create pdfcpu.json Ji_Matt_Cover_Letter.pdf
}

# ============================================================================
# PDFCPU RESUME GENERATION
# ============================================================================

export def "jobby resume pdfcpu" []: nothing -> nothing {
  let cv = (jobby importjson)

  let font = if (^pdfcpu fonts list | to text | str contains $FONTS.regular) {
    $FONTS.regular
  } else {
    $FONTS.fallback
  }

  let golden_ratio = 1.61
  let font_size = 12
  let lm = (0.5 * $CM_TO_POINTS | into int)
  let rm = (2 * $CM_TO_POINTS | into int)

  let loc = ($cv.basics.location? | default {})
  let contact_info = [
    ($cv.basics.name? | default "")
    ($loc.address? | default "")
    $"($loc.countryCode? | default '') ($loc.postalCode? | default '')"
    ($cv.basics.phone? | default "")
    ($cv.basics.email? | default "")
  ] | str join "\n"

  let spec = {
    paper: "A4"
    pages: {
      "1": {
        content: {
          text: [
            {
              font: { name: $font, size: ($font_size * ($golden_ratio ** 2) | into int) }
              value: ($cv.basics.name? | default "")
              pos: [$lm $A4_HEIGHT]
            }
            {
              font: { name: $font, size: $font_size }
              value: $contact_info
              pos: [$lm ($A4_HEIGHT - (12 * $font_size))]
            }
          ]
          image: [
            {
              src: "https://jisifu.envs.net/content/pics/profile.svg"
              pos: [($A4_WIDTH - $rm) $A4_HEIGHT]
              align: "top"
              height: 100
            }
          ]
        }
      }
    }
  }
  _safe_save --force ($spec | to json -i 2) "pdfcpu.json"

  ^pdfcpu create pdfcpu.json Ji_Matt_CV.pdf
}

# ============================================================================
# MAIN ENTRY POINT
# ============================================================================

export def "jobby resume" []: nothing -> nothing {
  let repo = (_jobby_nixconfig_root)
  if $repo != null {
    jobby resume build --open | ignore
  } else {
    jobby resume typst
    _jobby_open_pdf "Ji_Matt_CV.pdf"
  }
}

# ============================================================================
# M3: READ-ONLY ENVELOPE RADAR (himalaya envelope list; never sends)
# ============================================================================

const JOBBY_RADAR_PATTERN = '(?i)(application|bewerb|job|jobs|hiring|recruiter|recruit|interview|vorstellungsgespr|offer|angebot|candidate|kandidat|loopcv|djinni|studysmarter|linkedin|indeed|stepstone|xing|lever|greenhouse|ashby|workday|bamboohr|smartrecruiters|personio)'

export def "jobby radar" [
  --limit(-n): int = 25
  --mailbox(-m): string = ""
  --only-jobs
]: nothing -> table {
  if (which himalaya | is-empty) {
    error make { msg: "himalaya not found in PATH" }
  }
  let raw = if ($mailbox | is-not-empty) {
    ^himalaya envelope list -m $mailbox -s $limit
  } else {
    ^himalaya envelope list -s $limit
  }
  let rows = (
    $raw
    | lines
    | where {|l| ($l | str starts-with "│") and ($l | str contains "┆") and not ($l | str contains "ID     ┆") }
    | each {|l|
      let cols = (
        $l
        | str trim -c '│'
        | split row '┆'
        | each {|c| $c | str trim }
      )
      if ($cols | length) < 6 {
        null
      } else {
        let subject = ($cols | get 2)
        let sender = ($cols | get 3)
        let is_job = (($subject =~ $JOBBY_RADAR_PATTERN) or ($sender =~ $JOBBY_RADAR_PATTERN))
        {
          id: ($cols | get 0)
          flags: ($cols | get 1)
          subject: $subject
          from: $sender
          date: ($cols | get 4)
          size: ($cols | get 5)
          is_job: $is_job
        }
      }
    }
    | compact
  )
  if $only_jobs {
    $rows | where is_job == true
  } else {
    $rows
  }
}
