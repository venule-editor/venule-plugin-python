-- What the commands of venule-python do. Each function in `py` belongs to an entry in plugin.toml.
local py = {}

local function trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function count(n, one) return n .. " " .. one .. (n == 1 and "" or "s") end
local function add(list, x) list[#list + 1] = x end
local function lines(s) return ((s or ""):gsub("\r\n", "\n") .. "\n"):gmatch("(.-)\n") end
local function first_line(s) return trim(s):match("^[^\n]*") end

-- Paths from a program can be full ones, and those of a file are given from the project's folder.
local function same_file(a, b) return a == b or a:sub(-#b - 1) == "/" .. b end

-- A program from the project's own environment, or else the one that is installed for everything.
local function tool(name)
  for _, dir in ipairs({ ".venv", "venv" }) do
    -- Python itself is a link that leads out of the project, which counts as not there.
    if ven.exists(dir .. (name == "python" and "/pyvenv.cfg" or "/bin/" .. name)) then return dir .. "/bin/" .. name end
  end
  return name == "python" and "python3" or name
end

-- What takes care of the project's packages: "uv", "poetry" or nothing that is known.
local function manager()
  if ven.exists("uv.lock") then return "uv" end
  if ven.exists("poetry.lock") then return "poetry" end
  local project = ven.read("pyproject.toml") or ""
  if project:find("[tool.uv", 1, true) then return "uv" end
  if project:find("[tool.poetry", 1, true) then return "poetry" end
end

-- Checking ---------------------------------------------------------------------

-- Every checker has the arguments it runs with and a function that reads what it prints. That one
-- answers a list of { path, row, col, end_col, message, level, code }. Columns count characters.
local checkers = {}

-- More of them help nobody, and each takes time to look at.
local most = 1000

checkers.ruff = { args = { "check", "--output-format", "json-lines", "--no-fix", "." }, install = "uv tool install ruff" }
function checkers.ruff.read(out)
  local list = {}
  for line in lines(out) do
    local p = #list < most and line:sub(1, 1) == "{" and ven.json(line)
    if p and p.location then
      local one = p.end_location and p.end_location.row == p.location.row
      add(list, { path = p.filename, row = p.location.row, col = p.location.column, end_col = one and p.end_location.column or nil,
        message = p.message, level = p.code and p.code ~= "invalid-syntax" and "warning" or "error", code = p.code })
    end
  end
  return list
end

-- mypy and ty print a line for each: path:row:col: error: message  [code]
local function from_text(out)
  local list = {}
  for line in lines(out) do
    local path, row, col, rest = line:match("^(.-%.pyi?):(%d+):(%d+):(.*)$")
    if path then
      local end_row, end_col, more = rest:match("^(%d+):(%d+):(.*)$")
      if more then rest = more end
      local level, message = rest:match("^%s*(%a+)(.*)$")
      -- ty has the code right behind the level.
      local code = message and message:match("^%[([%w%-]+)%]")
      message = message and trim(message:gsub("^%[[%w%-]+%]", ""):gsub("^:", ""))
      if message and not code then
        local text, last = message:match("^(.-)%s+%[([%w%-]+)%]$")
        if text then message, code = text, last end
      end
      local before = list[#list]
      if level == "note" then
        if before and before.path == path and before.row == tonumber(row) then before.message = before.message .. "\n" .. message end
      elseif level == "error" or level == "warning" then
        if #list == most then break end
        -- mypy names the last character, not the one after it.
        add(list, { path = path, row = tonumber(row), col = tonumber(col), end_col = end_row == row and tonumber(end_col) + 1 or nil,
          message = message, level = level, code = code })
      end
    end
  end
  return list
end

checkers.mypy = { args = { "--show-column-numbers", "--show-error-end", "--no-pretty", "--no-error-summary", "--no-color-output" }, install = "uv tool install mypy", read = from_text }
checkers.ty = { args = { "check", "--output-format", "concise", "--color", "never" }, install = "uv tool install ty", read = from_text }

-- mypy wants to be told what to check, on the command line or in its settings.
function checkers.mypy.more()
  local parts = {
    ven.read("mypy.ini") or "", ven.read(".mypy.ini") or "",
    (ven.read("pyproject.toml") or ""):match("%[tool%.mypy%](.-)\n%[") or (ven.read("pyproject.toml") or ""):match("%[tool%.mypy%](.*)") or "",
    (ven.read("setup.cfg") or ""):match("%[mypy%](.*)") or "",
  }
  for _, text in ipairs(parts) do
    for line in lines(text) do if line:match("^files%s*=") or line:match("^packages%s*=") or line:match("^modules%s*=") then return {} end end
  end
  return { "--exclude", "^venv/", "." }
end

local function from_pyright(out)
  local list = {}
  local report = ven.json(out:match("{.*}") or "")
  for _, d in ipairs(report and report.generalDiagnostics or {}) do
    if #list == most then break end
    if d.file and d.range and (d.severity == "error" or d.severity == "warning") then
      local a, z = d.range.start, d.range["end"]
      add(list, { path = d.file, row = a.line + 1, col = a.character + 1, end_col = z.line == a.line and z.character + 1 or nil,
        message = d.message, level = d.severity, code = d.rule })
    end
  end
  return list
end
checkers.basedpyright = { args = { "--outputjson" }, install = "uv tool install basedpyright", read = from_pyright }
checkers.pyright = { args = { "--outputjson" }, install = "npm install -g pyright", read = from_pyright }

-- The programs that run now, and the rules that the last check named, by "path:row".
local going, rules = {}, {}
-- Which checkers had something to say, so that a later check with others takes it away.
local marked = {}

-- Checkers count characters, Venule counts bytes.
local function byte_col(text, col)
  if not col or not text or not text:find("[\128-\255]") then return col end
  local at = 1
  for _ = 2, col do
    at = at + 1
    while (text:byte(at) or 0) >= 128 and text:byte(at) < 192 do at = at + 1 end
  end
  return at
end

local function place_in_bytes(list)
  local by_path = {}
  for _, p in ipairs(list) do
    by_path[p.path] = by_path[p.path] or {}
    add(by_path[p.path], p)
  end
  for path, own in pairs(by_path) do
    local text = ven.read(path)
    if text and text:find("[\128-\255]") then
      local wanted, row = {}, 0
      for _, p in ipairs(own) do wanted[p.row] = "" end
      for line in lines(text) do row = row + 1 if wanted[row] then wanted[row] = line end end
      for _, p in ipairs(own) do p.col, p.end_col = byte_col(wanted[p.row], p.col), byte_col(wanted[p.row], p.end_col) end
    end
  end
end

-- Ruff and pyright give full paths. What is in front of the project's own is the same for all.
local function short_paths(list)
  local front
  for _, p in ipairs(list) do
    if p.path:sub(1, 1) == "/" then
      if not front or p.path:sub(1, #front) ~= front then
        front = nil
        local at = 1
        while at and not front do
          if ven.exists(p.path:sub(at + 1)) then front = p.path:sub(1, at) end
          at = p.path:find("/", at + 1, true)
        end
      end
      if front then p.path = p.path:sub(#front + 1) end
    end
  end
end

local function finish(run, here)
  local report, errors, warnings, mine, full = {}, 0, 0, false, false
  for _, name in ipairs(run.names) do
    local list = run.found[name]
    if list then
      if #list == most then full = true end
      if #run.names > 1 and #list > 0 then add(report, name) end
      for _, p in ipairs(list) do
        if p.level == "error" then errors = errors + 1 else warnings = warnings + 1 end
        if here ~= "" and same_file(p.path, here) then mine = true end
        add(report, p.path .. ":" .. p.row .. ": " .. p.message)
      end
      if #list > 0 then add(report, "") end
    end
  end
  local total = errors + warnings
  if #run.wrong > 0 then
    for _, l in ipairs(report) do add(run.output, l) end
    ven.panel("Check", run.output, total > 0 and "keep" or "show")
    return ven.say(run.wrong[1], "bad")
  end
  if total == 0 then
    ven.panel("Check", { "No problems" }, "keep")
    return ven.say("No problems", "good")
  end
  local what = {}
  if errors > 0 then add(what, count(errors, "error")) end
  if warnings > 0 then add(what, count(warnings, "warning")) end
  ven.panel("Check", report, "keep")
  ven.say((full and "At least " or "") .. table.concat(what, " and ") .. ". " .. (mine and "]d goes there" or "Space d lists them") .. ", Space o shows more", errors > 0 and "bad" or nil)
end

function py.check(file)
  local names = {}
  for name in tostring(ven.setting("check")):gmatch("[^%s,]+") do
    if not checkers[name] then return ven.say("There is no checker called " .. name .. ". There are ruff, mypy, basedpyright, pyright and ty", "bad") end
    add(names, name)
  end
  if #names == 0 then return ven.say("The setting `check` names no checker", "bad") end
  for _, number in pairs(going) do ven.stop(number) end
  going, rules = {}, {}
  for name in pairs(marked) do ven.problems(name, {}) end
  marked = {}
  ven.say("Checking…")

  local run = { names = names, left = #names, found = {}, wrong = {}, output = {} }
  for _, name in ipairs(names) do
    local checker = checkers[name]
    local command = { tool(name), beside = true }
    for _, a in ipairs(checker.args) do add(command, a) end
    for _, a in ipairs(checker.more and checker.more() or {}) do add(command, a) end
    local number
    number = ven.run(command, function(result)
      -- A newer check has taken its place.
      if going[name] ~= number then return end
      going[name] = nil
      local list = checker.read(result.out)
      if result.code == -1 then
        add(run.wrong, trim(result.err) ~= "" and name .. " did not start. Get it with: " .. checker.install or "The check was stopped")
      elseif #list == 0 and result.code ~= 0 then
        -- It did not get as far as the code, for example because of a mistake in its settings.
        add(run.wrong, name .. " did not work")
        for l in lines(trim(result.err .. "\n" .. result.out)) do add(run.output, l) end
      end
      short_paths(list)
      place_in_bytes(list)
      for _, p in ipairs(list) do
        if p.code then
          p.message = p.message .. " (" .. p.code .. ")"
          if name == "ruff" then rules[p.path .. ":" .. p.row] = p.code end
        end
      end
      run.found[name], marked[name] = list, true
      ven.problems(name, list)
      run.left = run.left - 1
      if run.left == 0 then finish(run, file.path) end
    end)
    going[name] = number
  end
end

-- Ruff on one file ---------------------------------------------------------------

-- The lines that differ, as one change.
local function difference(old, new)
  local a, b = {}, {}
  for l in lines(old) do add(a, l) end
  for l in lines(new) do add(b, l) end
  local from = 1
  while from <= #a and from <= #b and a[from] == b[from] do from = from + 1 end
  local x, y = #a, #b
  while x >= from and y >= from and a[x] == b[y] do x, y = x - 1, y - 1 end
  local put = {}
  for i = from, y do add(put, b[i]) end
  return { row = from, end_row = x, lines = put }
end

function py.fix(file)
  local text = file:text()
  local name = file.path ~= "" and file.path or "new.py"
  ven.run({ tool("ruff"), "check", "--fix-only", "--extend-select", "I", "--stdin-filename", name, "-", input = text }, function(result)
    if result.code == -1 then return ven.say("Ruff did not start. Get it with: " .. checkers.ruff.install, "bad") end
    if result.code ~= 0 or (result.out == "" and text ~= "") then return ven.say("Ruff: " .. (first_line(result.err) or "it gave no text back"), "bad") end
    local new = result.out:gsub("\r\n", "\n")
    if new == text then return ven.say("Nothing to fix") end
    file:edit(difference(text, new))
    ven.say("Fixed. u takes it back", "good")
  end)
end

function py.explain(file)
  local row = file:cursor().row
  local code = (file:line(row) or ""):match("#%s*noqa:%s*(%u+%d+)")
  for place, c in pairs(rules) do
    if same_file(place, file.path .. ":" .. row) and c:match("^%u+%d+$") then code = c end
  end
  ven.ask("Rule to explain, such as F401:", function(answer)
    local name = trim(answer):upper()
    if not name:match("^%u+%d+$") then return ven.say("“" .. answer .. "” is no rule of Ruff", "bad") end
    ven.run({ tool("ruff"), "rule", name }, function(result)
      if result.code == -1 then return ven.say("Ruff did not start. Get it with: " .. checkers.ruff.install, "bad") end
      if result.code ~= 0 then return ven.say("Ruff knows no rule " .. name, "bad") end
      ven.panel(name, trim(result.out))
    end)
  end, code or "")
end

-- Running ----------------------------------------------------------------------

-- The name to import the file at `path` by.
local function module_of(path)
  local name = path:gsub("^src/", ""):gsub("%.pyi?w?$", ""):gsub("/__init__$", "")
  return (name:gsub("/", "."))
end

function py.run_file(file)
  local path = file.path
  if path == "" or not ven.exists(path) then return ven.say("Save this file first", "bad") end
  local command = {}
  local script = false
  for r = 1, math.min(file:rows(), 50) do if file:line(r):match("^# /// script%s*$") then script = true end end
  local python = tool("python")
  local with = manager()
  if script then
    -- It says itself which packages it needs, and uv gets them.
    command = { "uv", "run", "--script", path }
  else
    if python == "python3" and with then command = { with, "run", "python" } else command = { python } end
    -- So that its output comes while it runs.
    add(command, "-u")
    local dir = path:match("^(.*)/[^/]*$")
    if dir and ven.exists(dir .. "/__init__.py") and path:sub(1, 1) ~= "/" then
      -- Only so can a file in a package import what is next to it.
      add(command, "-m")
      add(command, module_of(path))
    else
      add(command, path)
    end
  end
  command.output = "show"
  ven.run(command, function(result)
    if result.code == -1 and trim(result.err) ~= "" then return ven.say(command[1] .. " did not start: " .. first_line(result.err), "bad") end
    if result.code == -1 then return ven.say(path .. " was stopped") end
    ven.say(path .. (result.code == 0 and " is done" or " ended with code " .. result.code), result.code == 0 and "good" or "bad")
  end)
end

-- Packages ---------------------------------------------------------------------

local menus = {
  uv = {
    { "add", "a package, --dev for one that only you need" }, { "remove", "a package" },
    { "sync", "install what the project needs" }, { "lock --upgrade", "newer versions" }, { "tree", "which package needs which" },
    { "run", "a program in the project's environment" }, { "venv", "make .venv" }, { "init", "a new project here" },
    { "python pin", "choose the version of Python" }, { "pip install", "without noting it in the project" },
    { "pip list --outdated", "what has a newer version" }, { "build", "make the files to publish" },
  },
  poetry = {
    { "add", "a package, --group dev for one that only you need" }, { "remove", "a package" },
    { "install", "what the project needs" }, { "update", "newer versions" }, { "show --tree", "which package needs which" },
    { "run", "a program in the project's environment" }, { "show --outdated", "what has a newer version" },
    { "lock", "write poetry.lock" }, { "check", "look for mistakes in pyproject.toml" }, { "build", "make the files to publish" },
  },
  pip = {
    { "install", "a package" }, { "install -r requirements.txt", "what the project needs" }, { "install -e .", "the project itself" },
    { "uninstall -y", "a package" }, { "list", "what is installed" }, { "list --outdated", "what has a newer version" },
    { "show", "more about a package" }, { "check", "whether the packages fit together" },
  },
}

-- Splits what you type like a shell does: at spaces, except in quotes.
local function words(s)
  local out, at = {}, 1
  while true do
    at = s:find("%S", at)
    if not at then return out end
    local word = ""
    while at <= #s and not s:sub(at, at):match("%s") do
      local c = s:sub(at, at)
      local stop = (c == "'" or c == '"') and s:find(c, at + 1, true)
      if stop then
        word, at = word .. s:sub(at + 1, stop - 1), stop + 1
      else
        word, at = word .. c, at + 1
      end
    end
    add(out, word)
  end
end

function py.packages()
  local name = manager()
  local start = { name }
  if not name then
    local python = tool("python")
    -- Without an environment pip would change the system's Python, so uv is the way to begin.
    if python == "python3" then name, start = "uv", { "uv" } else name, start = "pip", { python, "-m", "pip" } end
    -- An environment that uv made has no pip in it.
    local made = ven.read((python:gsub("bin/python$", "pyvenv.cfg"))) or ""
    if name == "pip" and ("\n" .. made):find("\nuv = ", 1, true) then start = { "uv", "pip" } end
  end
  local items = {}
  for _, x in ipairs(menus[name]) do add(items, { title = x[1], note = x[2] }) end
  ven.pick(name, items, function(item)
    ven.ask(name, function(line)
      local command = { output = "show" }
      for _, w in ipairs(start) do add(command, w) end
      local more = words(line)
      if #more == 0 then return end
      for _, w in ipairs(more) do add(command, w) end
      ven.run(command, function(result)
        if result.code == -1 and trim(result.err) ~= "" then return ven.say(name .. " did not start: " .. first_line(result.err), "bad") end
        local good = result.code == 0
        ven.say(name .. " " .. trim(line) .. (good and " is done" or " failed"), good and "good" or "bad")
      end)
    end, item.title .. " ")
  end)
end

-- Tests ------------------------------------------------------------------------

-- How many folders two paths have in common, wherever they are in them.
local function nearness(a, b)
  local has, n = {}, 0
  for part in (a:match("^(.*)/") or ""):gmatch("[^/]+") do has[part] = true end
  for part in (b:match("^(.*)/") or ""):gmatch("[^/]+") do if has[part] then n = n + 1 end end
  return n
end

-- Goes to the one of `paths` that is closest to `from`, and asks if several are.
local function go_to(from, paths)
  local best, top = {}, -1
  for _, path in ipairs(paths) do
    local n = nearness(from, path)
    if n > top then best, top = {}, n end
    if n == top then add(best, path) end
  end
  if #best == 1 then return ven.open(best[1]) end
  ven.pick("Go to", best, function(path) ven.open(path) end)
end

function py.code_and_tests(file)
  local name = file.path:match("([^/]+)%.pyw?$")
  if not name then return ven.say("Save this file first", "bad") end
  if name == "conftest" then return ven.say("This file belongs to all tests") end
  local code = name:match("^test_(.+)$") or name:match("^(.+)_test$")
  if code then
    local found = ven.find("**/" .. code .. ".py")
    if #found == 0 then found = ven.find("**/" .. code .. "/__init__.py") end
    if #found == 0 then return ven.say("There is no " .. code .. ".py in this project") end
    return go_to(file.path, found)
  end
  -- A package is tested under its own name.
  local dir = file.path:match("([^/]+)/__init__%.pyw?$")
  if name == "__init__" then name = dir or "init" end
  local found = ven.find("**/test_" .. name .. ".py")
  for _, path in ipairs(ven.find("**/" .. name .. "_test.py")) do add(found, path) end
  if #found > 0 then return go_to(file.path, found) end

  local path = "tests/test_" .. name .. ".py"
  local module = module_of(file.path)
  local from, last = module:match("^(.*)%.([^%.]+)$")
  ven.create(path, (from and "from " .. from .. " import " .. last or "import " .. module) .. "\n\n\ndef test_" .. name:gsub("^_+", "") .. "():\n    assert " .. (last or module) .. "\n")
  ven.say(path .. " is new. :w saves it")
end

return py
