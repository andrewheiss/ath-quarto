-- Shortcode that builds a BibTeX block for research pages from front matter, so
-- the citation details live in one place: `citation:` (plus `title`, `author`,
-- `doi`) feeds both Quarto's citation_* meta tags and the BibTeX here.
--
-- Quarto's own citation appendix is turned off with `appendix-cite-as: false`
-- in research/_metadata.yml since Quarto keeps appendix sections out of the TOC,
-- and its BibTeX converts titles to title case and misparses middle initials
-- ("Judith G. Kelley" -> "G. Kelley, Judith").
--
-- BibTeX conventions (matching what Zotero/Better BibTeX export):
-- - titles are whatever `citation.title` says, which should be sentence case;
--   styles that need title case (Chicago, etc.) convert it themselves
-- - dates use biblatex's `date = {YYYY-MM}` instead of year/month

local stringify = pandoc.utils.stringify

local function str(x)
  if x == nil then return nil end
  local s = stringify(x)
  if s == "" then return nil end
  return s
end

-- Quarto normalizes `issued` into a map with an `iso-8601` string and
-- `date-parts`, so stringify() on the whole thing mashes them together
local function date_str(x)
  if x == nil then return nil end
  local s
  if type(x) == "table" and x["iso-8601"] then
    s = str(x["iso-8601"])
  elseif type(x) == "table" and x.year then
    -- Zotero-style {year, month, day}
    s = table.concat(pandoc.List({ x.year, x.month, x.day }):filter(function(v) return v end):map(str), "-")
  else
    s = str(x)
  end
  if not s then return nil end
  -- Zero-pad to YYYY, YYYY-MM, or YYYY-MM-DD
  local parts = {}
  for d in s:gmatch("%d+") do table.insert(parts, d) end
  if #parts == 0 then return s end
  local out = { string.format("%04d", tonumber(parts[1])) }
  for i = 2, math.min(3, #parts) do table.insert(out, string.format("%02d", tonumber(parts[i]))) end
  return table.concat(out, "-")
end

-- Names can be strings ("Andrew Heiss"), maps with `name` (front matter
-- `author:`), or Zotero/CSL maps with `family`/`given` (or `literal`). Returns
-- {bib = name for BibTeX, family = family name for the citation key}
local function names(list)
  local out = {}
  if list == nil then return out end
  -- A single name can come through as a string or a map
  if pandoc.utils.type(list) ~= "List" then list = { list } end
  for _, a in ipairs(list) do
    local family, given, literal
    if type(a) == "table" and (a.family or a.given) then
      family, given = str(a.family), str(a.given)
    elseif type(a) == "table" and (a.name or a.literal) then
      literal = str(a.name or a.literal)
    else
      literal = str(a)
    end
    if family then
      -- "Family, Given" is unambiguous for BibTeX with multi-word names
      table.insert(out, { bib = given and (family .. ", " .. given) or family, family = family })
    elseif literal then
      table.insert(out, { bib = literal, family = literal:match("(%S+)$") })
    end
  end
  return out
end

local function bib_names(list)
  local out = {}
  for _, n in ipairs(list) do table.insert(out, n.bib) end
  return table.concat(out, " and ")
end

local bibtex_types = {
  ["article-journal"] = "article",
  ["chapter"] = "incollection",
  ["book"] = "book",
  ["paper-conference"] = "inproceedings",
  ["report"] = "techreport",
  ["manuscript"] = "unpublished",
}

local function bibtex(meta)
  local cit = meta.citation
  local authors = names(cit.author or meta.author)
  local date = date_str(cit.issued) or str(meta.date)
  local year = date:match("%d%d%d%d")

  -- Use the Zotero citation key if there is one
  local key = str(cit["citation-key"])
  if not key then
    local key_names = {}
    for i = 1, math.min(3, #authors) do
      table.insert(key_names, (authors[i].family:gsub("[^%w%-]", "")))
    end
    key = table.concat(key_names) .. ":" .. year
  end

  local fields = {}
  local function add(field, value)
    if value then table.insert(fields, { field, value }) end
  end
  local function add_names(field, list)
    local n = names(list)
    if #n > 0 then add(field, bib_names(n)) end
  end

  -- Zotero uses en dashes in page ranges
  local page = str(cit.page)
  if page then page = page:gsub("–", "-"):gsub("%-+", "--") end

  local type = str(cit.type)
  local container = str(cit["container-title"])

  add("author", #authors > 0 and bib_names(authors) or nil)
  add("title", str(cit.title) or str(meta.title))
  if type == "chapter" then
    add("booktitle", container)
    add_names("editor", cit.editor)
    add_names("translator", cit.translator)
    add("chapter", str(cit["chapter-number"]))
    add("edition", str(cit.edition))
    add("publisher", str(cit.publisher))
    add("address", str(cit["publisher-place"]))
  elseif type == "manuscript" then
    add("note", str(cit.genre))
  else
    add("journal", container)
  end
  add("volume", str(cit.volume))
  add("number", str(cit.issue))
  add("pages", page)
  add("date", date)
  add("doi", str(cit.doi) or str(cit.DOI) or str(meta.doi))
  add("isbn", str(cit.isbn))

  local lines = { "@" .. (bibtex_types[type] or "misc") .. "{" .. key .. "," }
  for i, f in ipairs(fields) do
    local sep = i < #fields and "," or "}"
    table.insert(lines, "    " .. f[1] .. " = {" .. f[2] .. "}" .. sep)
  end
  return table.concat(lines, "\n")
end

-- {{< bibtex >}}: emit a copyable BibTeX code block for the page; the heading
-- (usually `## Citation`) goes in the markdown wherever it should be
return {
  ["bibtex"] = function(args, kwargs, meta)
    if not meta.citation then
      quarto.log.warning("{{< bibtex >}} used on a page without `citation:` metadata")
      return pandoc.Null()
    end
    return pandoc.Blocks({ pandoc.CodeBlock(bibtex(meta), pandoc.Attr("", { "bibtex" })) })
  end
}
