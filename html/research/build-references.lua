-- Pre-render script: build the formatted reference for each research item from
-- its `citation:` metadata and write it to that item's _metadata.yml as
-- `pub-reference`, where both the listing (html/research/listing.ejs) and
-- the title block (html/research/title-block.html) can see and use it.
--
-- Listings read each item's YAML (front matter + directory _metadata.yml), not
-- metadata set by filters, so this has to happen before rendering. It runs via
-- `pre-render` in _quarto.yml; the generated _metadata.yml files are gitignored.
--
-- Formatting comes from html/research/chicago-notes-all-authors.csl (Chicago
-- 18 notes, never "et al."). I add some extra formatting things to beyond that 
-- too: my name in bold and coauthor names linked to their `url:` from the 
-- `author:` list in the YAML frontmatter.
--
-- If I ever need ato fully override stuff, a manually written `pub-reference` 
-- entry in an item's front matter takes precedence over the generated one

local stringify = pandoc.utils.stringify
local path = pandoc.path

local CSL = "html/research/chicago-notes-all-authors.csl"
local ME = "Andrew Heiss"

local function str(x)
  if x == nil then return nil end
  local s = stringify(x)
  if s == "" then return nil end
  return s
end

local function read_file(file)
  local f = io.open(file, "r")
  if not f then return nil end
  local txt = f:read("a")
  f:close()
  return txt
end

-- Names can be strings ("Andrew Heiss"), maps with `name`/`url` (front matter
-- `author:`), or Zotero/CSL maps with `family`/`given` (or `literal`)
local function names(list)
  local out = {}
  if list == nil then return out end
  if pandoc.utils.type(list) ~= "List" then list = { list } end
  for _, a in ipairs(list) do
    local name, url
    if type(a) == "table" and (a.family or a.given) then
      name = table.concat(pandoc.List({ str(a.given), str(a.family) }):filter(function(x) return x end), " ")
    elseif type(a) == "table" and (a.name or a.literal) then
      name, url = str(a.name or a.literal), str(a.url)
    else
      name = str(a)
    end
    if name then table.insert(out, { name = name, url = url }) end
  end
  return out
end

-- Use literal names so citeproc prints them exactly as written (notes print
-- names First Last anyway, and this avoids guessing at family/given splits)
local function csl_names(list)
  local out = {}
  for _, n in ipairs(list) do table.insert(out, { literal = n.name }) end
  return out
end

-- Dates can be strings ("2021-07") or Zotero-style maps ({year, month, day})
local function date_parts(x)
  local parts = {}
  if type(x) == "table" and x.year then
    for _, k in ipairs({ "year", "month", "day" }) do
      if x[k] then table.insert(parts, tonumber(str(x[k]))) end
    end
  else
    for d in str(x):gmatch("%d+") do table.insert(parts, tonumber(d)) end
  end
  return { ["date-parts"] = { parts } }
end

-- Keep citeproc from title-casing things like transliterated titles
local function nocase(s)
  if not s then return nil end
  return pandoc.Inlines({ pandoc.Span(pandoc.Inlines(s), pandoc.Attr("", { "nocase" })) })
end

-- Protect the words listed in an item's `pub-info.title-nocase` (like package
-- names) from citeproc's title-casing.
-- `citation.title` is a plain string in Quarto (it also feeds the citation_*
-- meta tags and BibTeX), so this can't be done with markdown in the title itself.
-- Matches whole words only, so "R" doesn't match inside "Interpret".
local function format_title(s, nocase_words)
  local inlines = pandoc.Inlines({})
  local rest = s
  while #nocase_words > 0 do
    local first, last, word
    for _, w in ipairs(nocase_words) do
      local pat = "%f[%w]" .. w:gsub("%p", "%%%0") .. "%f[%W]"
      local i, j = rest:find(pat)
      if i and (not first or i < first) then first, last, word = i, j, w end
    end
    if not first then break end
    if first > 1 then inlines:extend(pandoc.Inlines(rest:sub(1, first - 1))) end
    inlines:insert(pandoc.Span({ pandoc.Str(word) }, pandoc.Attr("", { "nocase" })))
    rest = rest:sub(last + 1)
  end
  if #rest > 0 then inlines:extend(pandoc.Inlines(rest)) end
  return inlines
end

local function build_reference(meta)
  local cit = meta.citation
  local authors = names(cit.author or meta.author)

  -- Coauthor URLs always come from the front matter `author:` list, even when
  -- `citation.author` (e.g. pasted from Zotero) is the source of the names
  local urls = {}
  for _, a in ipairs(names(meta.author)) do
    if a.url then urls[a.name] = a.url end
  end

  local item = {
    id = "item",
    type = str(cit.type),
    title = format_title(str(cit.title) or str(meta.title),
      meta["pub-info"] and meta["pub-info"]["title-nocase"]
        and pandoc.List(meta["pub-info"]["title-nocase"]):map(str) or {}),
    author = csl_names(authors),
    ["container-title"] = str(cit["container-title"]),
    volume = str(cit.volume),
    issue = str(cit.issue),
    page = str(cit.page),
    DOI = str(cit.doi) or str(cit.DOI) or str(meta.doi),
    publisher = str(cit.publisher),
    ["publisher-place"] = str(cit["publisher-place"]),
    genre = str(cit.genre),
    ["chapter-number"] = str(cit["chapter-number"]),
    edition = str(cit.edition),
    ["reviewed-title"] = str(cit["reviewed-title"]),
    ["original-title"] = nocase(str(cit["original-title"])),
    issued = date_parts(cit.issued or meta.date),
  }
  if cit.editor then item.editor = csl_names(names(cit.editor)) end
  if cit.translator then item.translator = csl_names(names(cit.translator)) end
  if cit["reviewed-author"] then item["reviewed-author"] = csl_names(names(cit["reviewed-author"])) end

  local doc = pandoc.Pandoc(
    { pandoc.Para({ pandoc.Cite({ pandoc.Str("@item") }, { pandoc.Citation("item", "NormalCitation") }) }) },
    pandoc.Meta({ references = { item }, csl = CSL, lang = "en-US", ["suppress-bibliography"] = true })
  )
  local processed = pandoc.utils.citeproc(doc)

  -- Note styles put the formatted citation inside a footnote
  local inlines
  pandoc.walk_block(processed.blocks[1], {
    Note = function(n) inlines = pandoc.utils.blocks_to_inlines(n.content) end
  })
  inlines = inlines or processed.blocks[1].content

  -- Unwrap plain and nocase spans (citeproc leaves them around, sometimes
  -- merged or nested), keeping any other spans
  local plain = pandoc.Plain(inlines):walk({
    Span = function(s)
      if s.identifier == "" and (#s.classes == 0 or (#s.classes == 1 and s.classes[1] == "nocase"))
        and #s.attributes == 0 then
        return s.content
      end
    end
  })
  local html = pandoc.write(pandoc.Pandoc({ plain }), "html", { wrap_text = "none" })
  html = html:gsub("%s+$", "")

  -- House style: link coauthors, bold me
  for _, a in ipairs(authors) do
    local url = urls[a.name] or a.url
    if a.name ~= ME and url then
      local pat = a.name:gsub("%p", "%%%0")
      html = html:gsub(pat, '<a href="' .. url .. '">' .. a.name .. '</a>', 1)
    end
  end
  html = html:gsub(ME, "<strong>" .. ME .. "</strong>")

  return html
end

-- Find research items: research/<section>/<item>/index.qmd
local items = {}
for _, section in ipairs(pandoc.system.list_directory("research")) do
  local section_dir = path.join({ "research", section })
  local ok, entries = pcall(pandoc.system.list_directory, section_dir)
  if ok then
    for _, entry in ipairs(entries) do
      local qmd = path.join({ section_dir, entry, "index.qmd" })
      if read_file(qmd) then table.insert(items, path.join({ section_dir, entry })) end
    end
  end
end
table.sort(items)

local written = 0
for _, dir in ipairs(items) do
  local meta = pandoc.read(read_file(path.join({ dir, "index.qmd" })), "markdown").meta
  if meta.citation then
    local ok, ref = pcall(build_reference, meta)
    if not ok then
      io.stderr:write("build-references.lua: failed for " .. dir .. ": " .. tostring(ref) .. "\n")
    else
      local yml = "# Generated by html/research/build-references.lua from this item's\n" ..
        "# `citation:` metadata; don't edit by hand (it's gitignored and rebuilt on render)\n" ..
        "pub-reference: |-\n  " .. ref .. "\n"
      local file = path.join({ dir, "_metadata.yml" })
      -- Only write when something changed so quarto preview doesn't loop
      if read_file(file) ~= yml then
        local f = io.open(file, "w")
        f:write(yml)
        f:close()
        written = written + 1
      end
    end
  end
end

print("build-references.lua: " .. #items .. " research items, " .. written .. " references updated")
