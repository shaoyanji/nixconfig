{lib}: let
  primitive = value:
    lib.isString value
    || lib.isInt value
    || lib.isFloat value
    || lib.isBool value;
in rec {
  normalizeNode = value:
    if value == null
    then fragment []
    else if lib.isList value
    then fragment value
    else if lib.isAttrs value && value ? type
    then value
    else if primitive value
    then text value
    else throw "lumi-html: unsupported node value";

  normalizeChildren = children: map normalizeNode (lib.flatten [children]);

  text = value: {
    type = "text";
    value = toString value;
  };

  raw = value: {
    type = "raw";
    value = toString value;
  };

  fragment = children: {
    type = "fragment";
    children = normalizeChildren children;
  };

  el = name: attrs: children: {
    type = "element";
    inherit name attrs;
    children = normalizeChildren children;
  };

  meta = attrs: {
    type = "meta";
    inherit attrs;
  };

  link = attrs: {
    type = "link";
    inherit attrs;
  };

  stylesheet = href:
    link {
      rel = "stylesheet";
      inherit href;
    };

  page = {
    title,
    route,
    body ? [],
    head ? [],
    description ? null,
    lang ? "en",
  }: {
    type = "page";
    inherit title route description lang;
    body = normalizeChildren body;
    head = normalizeChildren head;
  };

  withHead = extra: page:
    page
    // {
      head = page.head ++ normalizeChildren extra;
    };

  withBody = extra: page:
    page
    // {
      body = normalizeChildren extra;
    };

  appendBody = extra: page:
    page
    // {
      body = page.body ++ normalizeChildren extra;
    };

  escapeHtml = value:
    lib.replaceStrings
    ["&" "<" ">" "\"" "'"]
    ["&amp;" "&lt;" "&gt;" "&quot;" "&#39;"]
    (toString value);

  renderAttrs = attrs:
    lib.concatStrings (
      lib.mapAttrsToList (
        name: value:
          if value == null || value == false
          then ""
          else if value == true
          then " ${name}"
          else " ${name}=\"${escapeHtml value}\""
      )
      attrs
    );

  renderNode = node:
    if node.type == "text"
    then escapeHtml node.value
    else if node.type == "raw"
    then node.value
    else if node.type == "fragment"
    then lib.concatMapStrings renderNode node.children
    else if node.type == "element"
    then "<${node.name}${renderAttrs node.attrs}>${lib.concatMapStrings renderNode node.children}</${node.name}>"
    else if node.type == "meta"
    then "<meta${renderAttrs node.attrs}>"
    else if node.type == "link"
    then "<link${renderAttrs node.attrs}>"
    else throw "lumi-html: unsupported node type ${node.type}";

  renderPage = page: ''
    <!doctype html>
    <html lang="${escapeHtml page.lang}">
    <head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <title>${escapeHtml page.title}</title>
    ${lib.optionalString (page.description != null) "<meta name=\"description\" content=\"${escapeHtml page.description}\">"}
    ${lib.concatMapStrings renderNode page.head}
    </head>
    <body>
    ${lib.concatMapStrings renderNode page.body}
    </body>
    </html>
  '';
}
