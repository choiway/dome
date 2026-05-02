local M = {}

local defaults = {
  profile = "lean",
  context_lines = 30,
  max_diagnostics = 20,
  diagnostics_min_severity = vim.diagnostic.severity.HINT,
  lsp_timeout_ms = 500,
  output_file = ".pi/dome-contexts.jsonl",
  root_markers = { ".git", ".pi" },
  max_text_bytes = 200000,
  max_treesitter_ancestors = 30,
  include_references = true,
  include_call_hierarchy = true,
  max_references = 25,
  max_incoming_calls = 20,
  max_outgoing_calls = 20,
  reference_context_lines = 0,
  call_hierarchy_timeout_ms = 800,
  omit_surrounding_text_when_selection = false,
  call_hierarchy_workspace_only = false,
  call_hierarchy_dedupe = true,
}

local profile_overrides = {
  lean = {
    context_lines = 20,
    max_diagnostics = 10,
    diagnostics_min_severity = vim.diagnostic.severity.WARN,
    max_references = 15,
    max_incoming_calls = 8,
    max_outgoing_calls = 8,
    omit_surrounding_text_when_selection = true,
    call_hierarchy_workspace_only = true,
    call_hierarchy_dedupe = true,
  },
  full = {
    profile = "full",
    diagnostics_min_severity = vim.diagnostic.severity.HINT,
    omit_surrounding_text_when_selection = false,
    call_hierarchy_workspace_only = false,
    call_hierarchy_dedupe = true,
  },
}

local function build_config(opts)
  opts = opts or {}
  local profile = profile_overrides[opts.profile] and opts.profile or defaults.profile
  local config = vim.tbl_deep_extend(
    "force",
    vim.deepcopy(defaults),
    vim.deepcopy(profile_overrides[profile] or {}),
    opts
  )
  config.profile = profile
  return config
end

M.config = build_config()

local severity_names = {
  [vim.diagnostic.severity.ERROR] = "ERROR",
  [vim.diagnostic.severity.WARN] = "WARN",
  [vim.diagnostic.severity.INFO] = "INFO",
  [vim.diagnostic.severity.HINT] = "HINT",
}

local function notify(message, level)
  vim.notify(message, level or vim.log.levels.INFO, { title = "Dome" })
end

local function normalize(path)
  if vim.fs and vim.fs.normalize then
    return vim.fs.normalize(path)
  end
  return vim.fn.fnamemodify(path, ":p")
end

local function dirname(path)
  if vim.fs and vim.fs.dirname then
    return vim.fs.dirname(path)
  end
  return vim.fn.fnamemodify(path, ":h")
end

local function joinpath(...)
  if vim.fs and vim.fs.joinpath then
    return vim.fs.joinpath(...)
  end
  return table.concat({ ... }, "/"):gsub("//+", "/")
end

local function is_absolute(path)
  return path:sub(1, 1) == "/" or path:match("^%a:[/\\]") ~= nil
end

local function path_exists(path)
  local uv = vim.uv or vim.loop
  return uv.fs_stat(path) ~= nil
end

local function starts_with(value, prefix)
  return value:sub(1, #prefix) == prefix
end

local function relative_to(path, root)
  path = normalize(path)
  root = normalize(root)
  if starts_with(path, root .. "/") then
    return path:sub(#root + 2)
  end
  if path == root then
    return "."
  end
  return vim.fn.fnamemodify(path, ":~:.")
end

local function find_root(start)
  start = start and start ~= "" and start or vim.fn.getcwd()
  start = normalize(start)
  if vim.fn.isdirectory(start) == 0 then
    start = dirname(start)
  end

  local fallback = normalize(vim.fn.getcwd())
  local home = normalize(vim.fn.expand("~"))
  local current = start

  while current and current ~= "" do
    for _, marker in ipairs(M.config.root_markers) do
      -- Pi stores global state in ~/.pi. Do not treat that as a project root.
      local is_global_pi = marker == ".pi" and current == home
      if not is_global_pi and path_exists(joinpath(current, marker)) then
        return current
      end
    end

    local parent = dirname(current)
    if parent == current then
      break
    end
    current = parent
  end

  return fallback
end

local function truncate_text(text)
  local max = M.config.max_text_bytes
  if not max or max <= 0 or #text <= max then
    return text, false
  end
  return text:sub(1, max) .. "\n[truncated by Dome: exceeded " .. tostring(max) .. " bytes]", true
end

local function get_lines_text(bufnr, start_line, end_line)
  local lines = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, end_line, false)
  local text = table.concat(lines, "\n")
  local truncated
  text, truncated = truncate_text(text)
  return text, truncated
end

local function iso_timestamp()
  return os.date("!%Y-%m-%dT%H:%M:%SZ")
end

local function make_id(created_at, file, line)
  local safe_time = created_at:gsub(":", "-")
  local slug = (file ~= "" and file or "buffer")
    :gsub("[^%w%-_%.]+", "-")
    :gsub("%-+", "-")
    :gsub("^%-", "")
    :gsub("%-$", "")
  if #slug > 80 then
    slug = slug:sub(#slug - 79)
  end
  local uv = vim.uv or vim.loop
  local suffix = string.format("%06x", tonumber(uv.hrtime() % 0xffffff))
  return string.format("%s-%s-%s-%s", safe_time, slug, tostring(line), suffix)
end

local function get_selection(bufnr, line1, line2)
  if not line1 or not line2 or line1 <= 0 or line2 <= 0 then
    return nil
  end
  if line2 < line1 then
    line1, line2 = line2, line1
  end

  local line_count = vim.api.nvim_buf_line_count(bufnr)
  line1 = math.max(1, math.min(line1, line_count))
  line2 = math.max(1, math.min(line2, line_count))

  local text, truncated = get_lines_text(bufnr, line1, line2)
  return {
    startLine = line1,
    endLine = line2,
    text = text,
    truncated = truncated or nil,
  }
end

local function get_surrounding_text(bufnr, cursor_line)
  local line_count = vim.api.nvim_buf_line_count(bufnr)
  local start_line = math.max(1, cursor_line - M.config.context_lines)
  local end_line = math.min(line_count, cursor_line + M.config.context_lines)
  local text, truncated = get_lines_text(bufnr, start_line, end_line)
  return {
    startLine = start_line,
    endLine = end_line,
    text = text,
    truncated = truncated or nil,
  }
end

local function get_diagnostics(bufnr)
  local diagnostics = vim.diagnostic.get(bufnr)
  local out = {}
  local max_diagnostics = math.max(0, M.config.max_diagnostics or 20)
  local min_severity = M.config.diagnostics_min_severity or vim.diagnostic.severity.HINT

  table.sort(diagnostics, function(a, b)
    local asev = a.severity or vim.diagnostic.severity.HINT
    local bsev = b.severity or vim.diagnostic.severity.HINT
    if asev == bsev then
      if (a.lnum or 0) == (b.lnum or 0) then
        return (a.col or 0) < (b.col or 0)
      end
      return (a.lnum or 0) < (b.lnum or 0)
    end
    return asev < bsev
  end)

  for _, diagnostic in ipairs(diagnostics) do
    local severity = diagnostic.severity or vim.diagnostic.severity.HINT
    if severity <= min_severity then
      if #out >= max_diagnostics then
        break
      end
      table.insert(out, {
        line = diagnostic.lnum + 1,
        col = diagnostic.col + 1,
        endLine = diagnostic.end_lnum and (diagnostic.end_lnum + 1) or nil,
        endCol = diagnostic.end_col and (diagnostic.end_col + 1) or nil,
        severity = severity_names[severity] or tostring(severity),
        source = diagnostic.source,
        code = diagnostic.code,
        message = diagnostic.message,
      })
    end
  end

  return out
end

local function get_treesitter_context(bufnr)
  if not vim.treesitter or not vim.treesitter.get_node then
    return nil
  end

  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local ok, node = pcall(vim.treesitter.get_node, {
    bufnr = bufnr,
    pos = { row - 1, col },
  })

  if not ok or not node then
    return nil
  end

  local ancestors = {}
  local current = node
  local limit = M.config.max_treesitter_ancestors or 30
  while current and #ancestors < limit do
    table.insert(ancestors, current:type())
    current = current:parent()
  end

  local sr, sc, er, ec = node:range()
  return {
    node = node:type(),
    range = {
      startLine = sr + 1,
      startCol = sc + 1,
      endLine = er + 1,
      endCol = ec + 1,
    },
    ancestors = ancestors,
  }
end

local symbol_kind_names = {
  [1] = "File",
  [2] = "Module",
  [3] = "Namespace",
  [4] = "Package",
  [5] = "Class",
  [6] = "Method",
  [7] = "Property",
  [8] = "Field",
  [9] = "Constructor",
  [10] = "Enum",
  [11] = "Interface",
  [12] = "Function",
  [13] = "Variable",
  [14] = "Constant",
  [22] = "EnumMember",
  [23] = "Struct",
  [25] = "Operator",
  [26] = "TypeParameter",
}

local identifier_node_types = {
  identifier = true,
  property_identifier = true,
  field_identifier = true,
  type_identifier = true,
}

local function first_nonblank_col(bufnr, line)
  local text = vim.api.nvim_buf_get_lines(bufnr, line - 1, line, false)[1] or ""
  local first = text:find("%S")
  return first and (first - 1) or 0
end

local function is_symbol_container(node_type)
  return node_type:find("function")
    or node_type:find("method")
    or node_type:find("constructor")
    or node_type == "function_item"
    or node_type == "function_declaration"
    or node_type == "function_definition"
    or node_type == "method_definition"
    or node_type == "method_declaration"
    or node_type == "variable_declarator"
    or node_type == "assignment_statement"
end

local function find_identifier_node(node, depth)
  if not node or depth <= 0 then
    return nil
  end
  if identifier_node_types[node:type()] then
    return node
  end
  for child in node:iter_children() do
    local found = find_identifier_node(child, depth - 1)
    if found then
      return found
    end
  end
  return nil
end

local function text_symbol_position(bufnr, line)
  if not line or line <= 0 then
    return nil
  end

  local text = vim.api.nvim_buf_get_lines(bufnr, line - 1, line, false)[1] or ""
  local patterns = {
    "^%s*async%s+function%s+([%a_][%w_]*)",
    "^%s*function%s+([%a_][%w_]*)",
    "^%s*def%s+([%a_][%w_]*)",
    "^%s*class%s+([%a_][%w_]*)",
    "^%s*local%s+function%s+([%a_][%w_]*)",
    "^%s*([%a_][%w_%.:]*)%s*=%s*function%s*%(",
    "^%s*const%s+([%a_$][%w_$]*)%s*=",
    "^%s*let%s+([%a_$][%w_$]*)%s*=",
    "^%s*var%s+([%a_$][%w_$]*)%s*=",
  }

  for _, pattern in ipairs(patterns) do
    local name = text:match(pattern)
    if name then
      local start_col = text:find(name, 1, true)
      if start_col then
        return { line = line - 1, character = start_col - 1 }
      end
    end
  end

  local method_name = text:match("^%s*([%a_$][%w_$]*)%s*[%(%:]")
  local non_symbols = { ["if"] = true, ["for"] = true, ["while"] = true, ["switch"] = true, ["catch"] = true }
  if method_name and not non_symbols[method_name] then
    local start_col = text:find(method_name, 1, true)
    if start_col then
      return { line = line - 1, character = start_col - 1 }
    end
  end

  return nil
end

local function get_symbol_position(bufnr, opts)
  opts = opts or {}
  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  local text_fallback_line = opts.range and opts.range > 0 and opts.line1 or row
  local fallback = text_symbol_position(bufnr, text_fallback_line)
    or { line = text_fallback_line - 1, character = first_nonblank_col(bufnr, text_fallback_line) }

  if not vim.treesitter or not vim.treesitter.get_node then
    return fallback
  end

  local target_line = row
  local target_col = col
  if opts.range and opts.range > 0 and opts.line1 then
    target_line = opts.line1
    target_col = first_nonblank_col(bufnr, opts.line1)
  end

  local ok, node = pcall(vim.treesitter.get_node, {
    bufnr = bufnr,
    pos = { target_line - 1, target_col },
  })
  if not ok or not node then
    return fallback
  end

  local current = node
  local container = nil
  local limit = M.config.max_treesitter_ancestors or 30
  while current and limit > 0 do
    if is_symbol_container(current:type()) then
      container = current
      break
    end
    current = current:parent()
    limit = limit - 1
  end

  if container then
    local identifier = find_identifier_node(container, 6)
    if identifier then
      local sr, sc = identifier:range()
      return { line = sr, character = sc }
    end
  end

  return fallback
end

local function make_position_params(bufnr, position)
  if position then
    return {
      textDocument = { uri = vim.uri_from_bufnr(bufnr) },
      position = { line = position.line, character = position.character },
    }
  end

  local ok, params = pcall(vim.lsp.util.make_position_params, 0, "utf-16")
  if ok and params then
    return params
  end

  ok, params = pcall(vim.lsp.util.make_position_params)
  if ok and params then
    return params
  end

  local row, col = unpack(vim.api.nvim_win_get_cursor(0))
  return {
    textDocument = { uri = vim.uri_from_bufnr(bufnr) },
    position = { line = row - 1, character = col },
  }
end

local function hover_to_string(contents)
  if not contents then
    return nil
  end

  local ok, lines = pcall(vim.lsp.util.convert_input_to_markdown_lines, contents)
  if ok and lines and #lines > 0 then
    local text = table.concat(lines, "\n")
    text = vim.trim(text)
    if text ~= "" then
      local truncated
      text, truncated = truncate_text(text)
      return text, truncated
    end
  end

  if type(contents) == "string" then
    return contents, false
  end

  return vim.inspect(contents), false
end

local function get_lsp_hover(bufnr, position)
  if not vim.lsp or not vim.lsp.buf_request_sync then
    return nil
  end

  local params = make_position_params(bufnr, position)
  local ok, responses = pcall(
    vim.lsp.buf_request_sync,
    bufnr,
    "textDocument/hover",
    params,
    M.config.lsp_timeout_ms
  )

  if not ok or not responses then
    return nil
  end

  for client_id, response in pairs(responses) do
    if response.result and response.result.contents then
      local text, truncated = hover_to_string(response.result.contents)
      if text and text ~= "" then
        local client = vim.lsp.get_client_by_id and vim.lsp.get_client_by_id(client_id) or nil
        return {
          client = client and client.name or tostring(client_id),
          text = text,
          truncated = truncated or nil,
        }
      end
    end
  end

  return nil
end

local function lsp_request_sync(bufnr, method, params, timeout)
  if not vim.lsp or not vim.lsp.buf_request_sync then
    return nil
  end
  local ok, responses = pcall(vim.lsp.buf_request_sync, bufnr, method, params, timeout)
  if not ok then
    return nil
  end
  return responses
end

local function uri_to_path(uri)
  if not uri then
    return nil
  end
  local ok, path = pcall(vim.uri_to_fname, uri)
  if ok and path and path ~= "" then
    return normalize(path)
  end
  return nil
end

local function loaded_buf_for_path(path)
  if not path then
    return nil
  end
  path = normalize(path)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" and normalize(name) == path then
        return b
      end
    end
  end
  return nil
end

local function read_snippet(path, line)
  if not path or not line then
    return nil
  end

  local context = M.config.reference_context_lines or 0
  local start_line = math.max(1, line - context)
  local end_line = math.max(start_line, line + context)
  local lines = nil
  local bufnr = loaded_buf_for_path(path)

  if bufnr then
    local line_count = vim.api.nvim_buf_line_count(bufnr)
    start_line = math.min(start_line, line_count)
    end_line = math.min(end_line, line_count)
    lines = vim.api.nvim_buf_get_lines(bufnr, start_line - 1, end_line, false)
  else
    local ok, file_lines = pcall(vim.fn.readfile, path)
    if ok and file_lines and #file_lines > 0 then
      start_line = math.min(start_line, #file_lines)
      end_line = math.min(end_line, #file_lines)
      lines = {}
      for i = start_line, end_line do
        if file_lines[i] then
          table.insert(lines, file_lines[i])
        end
      end
    end
  end

  if not lines or #lines == 0 then
    return nil
  end
  return table.concat(lines, "\n")
end

local function path_is_within_root(path, root)
  if not path or not root then
    return false
  end
  path = normalize(path)
  root = normalize(root)
  return path == root or starts_with(path, root .. "/")
end

local function location_key(loc)
  if not loc then
    return nil
  end
  return table.concat({
    loc.absoluteFile or loc.file or "",
    loc.line or "",
    loc.col or "",
    loc.endLine or "",
    loc.endCol or "",
  }, ":")
end

local function dedupe_locations(locations)
  local out = {}
  local seen = {}
  for _, loc in ipairs(locations or {}) do
    local key = location_key(loc)
    if key and not seen[key] then
      seen[key] = true
      table.insert(out, loc)
    end
  end
  return out
end

local function location_from_range(uri, range, root)
  if not uri or not range or not range.start then
    return nil
  end
  local path = uri_to_path(uri)
  local line = range.start.line + 1
  local loc = {
    file = path and relative_to(path, root) or nil,
    absoluteFile = path,
    line = line,
    col = range.start.character and (range.start.character + 1) or nil,
    endLine = range["end"] and range["end"].line and (range["end"].line + 1) or nil,
    endCol = range["end"] and range["end"].character and (range["end"].character + 1) or nil,
  }
  loc.text = read_snippet(path, line)
  return loc
end

local function call_hierarchy_symbol(item, root)
  if not item then
    return nil
  end
  local range = item.selectionRange or item.range
  local loc = location_from_range(item.uri, range, root) or {}
  return {
    name = item.name,
    kind = item.kind,
    kindName = symbol_kind_names[item.kind],
    detail = item.detail,
    file = loc.file,
    absoluteFile = loc.absoluteFile,
    line = loc.line,
    col = loc.col,
  }
end

local function get_lsp_references(bufnr, root, position)
  if not M.config.include_references then
    return nil
  end

  local params = make_position_params(bufnr, position)
  params.context = { includeDeclaration = false }
  local responses = lsp_request_sync(bufnr, "textDocument/references", params, M.config.lsp_timeout_ms)
  if not responses then
    return nil
  end

  local refs = {}
  local seen = {}
  local had_result = false
  for _, response in pairs(responses) do
    if type(response.result) == "table" then
      had_result = true
      for _, ref in ipairs(response.result) do
        local uri = ref.uri or ref.targetUri
        local range = ref.range or ref.targetSelectionRange
        local loc = location_from_range(uri, range, root)
        if loc then
          local key = table.concat({ loc.absoluteFile or loc.file or "", loc.line or "", loc.col or "", loc.endLine or "", loc.endCol or "" }, ":")
          if not seen[key] then
            seen[key] = true
            table.insert(refs, loc)
          end
        end
      end
    end
  end

  if not had_result then
    return nil
  end

  table.sort(refs, function(a, b)
    local af = a.file or a.absoluteFile or ""
    local bf = b.file or b.absoluteFile or ""
    if af == bf then
      return (a.line or 0) < (b.line or 0)
    end
    return af < bf
  end)

  local total = #refs
  local limit = math.max(0, M.config.max_references or 25)
  local items = {}
  for i = 1, math.min(total, limit) do
    table.insert(items, refs[i])
  end

  return {
    total = total,
    items = items,
    truncated = total > limit or nil,
  }
end

local function client_request_sync(client_id, method, params, timeout, bufnr)
  if not vim.lsp or not vim.lsp.get_client_by_id then
    return nil
  end
  local client = vim.lsp.get_client_by_id(client_id)
  if not client or not client.request_sync then
    return nil
  end
  local ok, response = pcall(client.request_sync, client, method, params, timeout, bufnr)
  if not ok or not response or response.err then
    return nil
  end
  return response.result
end

local function call_hierarchy_symbol_allowed(symbol, root)
  if not symbol then
    return false
  end
  if not M.config.call_hierarchy_workspace_only then
    return true
  end
  return path_is_within_root(symbol.absoluteFile, root)
end

local function call_hierarchy_location_allowed(loc, root)
  if not loc then
    return false
  end
  if not M.config.call_hierarchy_workspace_only then
    return true
  end
  return path_is_within_root(loc.absoluteFile, root)
end

local function call_hierarchy_entry_key(direction, symbol)
  return table.concat({
    direction,
    symbol and symbol.name or "",
    symbol and (symbol.absoluteFile or symbol.file) or "",
    symbol and symbol.line or "",
    symbol and symbol.col or "",
  }, ":")
end

local function insert_call_hierarchy_entry(entries, index_by_key, direction, field, symbol, calls)
  local key = call_hierarchy_entry_key(direction, symbol)
  local existing = M.config.call_hierarchy_dedupe and index_by_key[key] or nil
  local normalized_calls = M.config.call_hierarchy_dedupe and dedupe_locations(calls) or (calls or {})

  if existing then
    local entry = entries[existing]
    entry.calls = dedupe_locations(vim.list_extend(entry.calls or {}, normalized_calls))
    return
  end

  table.insert(entries, {
    [field] = symbol,
    calls = normalized_calls,
  })
  index_by_key[key] = #entries
end

local function get_lsp_call_hierarchy(bufnr, root, position)
  if not M.config.include_call_hierarchy then
    return nil
  end

  local timeout = M.config.call_hierarchy_timeout_ms or M.config.lsp_timeout_ms
  local responses = lsp_request_sync(bufnr, "textDocument/prepareCallHierarchy", make_position_params(bufnr, position), timeout)
  if not responses then
    return nil
  end

  local prepared = nil
  for client_id, response in pairs(responses) do
    if type(response.result) == "table" and #response.result > 0 then
      prepared = { client_id = client_id, item = response.result[1] }
      break
    end
  end
  if not prepared then
    return nil
  end

  local item = prepared.item
  local incoming_result = client_request_sync(prepared.client_id, "callHierarchy/incomingCalls", { item = item }, timeout, bufnr)
  local outgoing_result = client_request_sync(prepared.client_id, "callHierarchy/outgoingCalls", { item = item }, timeout, bufnr)
  if type(incoming_result) ~= "table" then
    incoming_result = {}
  end
  if type(outgoing_result) ~= "table" then
    outgoing_result = {}
  end

  local incoming = {}
  local incoming_seen = {}
  for _, call in ipairs(incoming_result) do
    local from = call_hierarchy_symbol(call.from, root)
    local calls = {}
    for _, range in ipairs(call.fromRanges or {}) do
      local loc = location_from_range(call.from and call.from.uri, range, root)
      if call_hierarchy_location_allowed(loc, root) then
        table.insert(calls, loc)
      end
    end
    if M.config.call_hierarchy_dedupe then
      calls = dedupe_locations(calls)
    end
    if call_hierarchy_symbol_allowed(from, root) and (#calls > 0 or not M.config.call_hierarchy_workspace_only) then
      insert_call_hierarchy_entry(incoming, incoming_seen, "incoming", "from", from, calls)
    end
  end

  local outgoing = {}
  local outgoing_seen = {}
  for _, call in ipairs(outgoing_result) do
    local to = call_hierarchy_symbol(call.to, root)
    local calls = {}
    for _, range in ipairs(call.fromRanges or {}) do
      local loc = location_from_range(item.uri, range, root)
      if call_hierarchy_location_allowed(loc, root) then
        table.insert(calls, loc)
      end
    end
    if M.config.call_hierarchy_dedupe then
      calls = dedupe_locations(calls)
    end
    if call_hierarchy_symbol_allowed(to, root) and (#calls > 0 or not M.config.call_hierarchy_workspace_only) then
      insert_call_hierarchy_entry(outgoing, outgoing_seen, "outgoing", "to", to, calls)
    end
  end

  local incoming_limit = math.max(0, M.config.max_incoming_calls or 20)
  local outgoing_limit = math.max(0, M.config.max_outgoing_calls or 20)
  local total_incoming = #incoming
  local total_outgoing = #outgoing
  local limited_incoming = {}
  local limited_outgoing = {}

  for i = 1, math.min(total_incoming, incoming_limit) do
    table.insert(limited_incoming, incoming[i])
  end
  for i = 1, math.min(total_outgoing, outgoing_limit) do
    table.insert(limited_outgoing, outgoing[i])
  end

  return {
    symbol = call_hierarchy_symbol(item, root),
    totalIncoming = total_incoming,
    totalOutgoing = total_outgoing,
    incoming = limited_incoming,
    outgoing = limited_outgoing,
    truncated = (total_incoming > incoming_limit or total_outgoing > outgoing_limit) or nil,
  }
end

local function encode_json(value)
  if vim.json and vim.json.encode then
    return vim.json.encode(value)
  end
  return vim.fn.json_encode(value)
end

local function ensure_parent_dir(path)
  local dir = dirname(path)
  if vim.fn.isdirectory(dir) == 0 then
    vim.fn.mkdir(dir, "p")
  end
end

local function append_jsonl(path, record)
  ensure_parent_dir(path)
  local file, err = io.open(path, "a")
  if not file then
    error("failed to open " .. path .. ": " .. tostring(err))
  end
  file:write(encode_json(record))
  file:write("\n")
  file:close()
end

function M.collect(opts)
  opts = opts or {}

  local bufnr = opts.bufnr or vim.api.nvim_get_current_buf()
  local cursor = vim.api.nvim_win_get_cursor(0)
  local cursor_line = cursor[1]
  local cursor_col = cursor[2] + 1
  local file_abs = vim.api.nvim_buf_get_name(bufnr)
  local root = find_root(file_abs ~= "" and file_abs or vim.fn.getcwd())
  local file_rel = file_abs ~= "" and relative_to(file_abs, root) or ""
  local created_at = iso_timestamp()
  local has_range = opts.line1 and opts.line2 and opts.line1 ~= opts.line2

  -- A single-line explicit range is also meaningful when invoked from :'<,'> on one line.
  if opts.range and opts.range > 0 then
    has_range = true
  end

  local output_path = M.config.output_file
  if not is_absolute(output_path) then
    output_path = joinpath(root, output_path)
  end

  local selection = has_range and get_selection(bufnr, opts.line1, opts.line2) or nil
  local surrounding_text = nil
  if not (selection and M.config.omit_surrounding_text_when_selection) then
    surrounding_text = get_surrounding_text(bufnr, cursor_line)
  end

  local symbol_position = get_symbol_position(bufnr, {
    range = opts.range,
    line1 = opts.line1,
    line2 = opts.line2,
  })
  local hover = get_lsp_hover(bufnr, symbol_position)
  local references = get_lsp_references(bufnr, root, symbol_position)
  local call_hierarchy = get_lsp_call_hierarchy(bufnr, root, symbol_position)

  return {
    source = "dome.nvim",
    version = 1,
    id = make_id(created_at, file_rel, cursor_line),
    createdAt = created_at,
    cwd = root,
    file = file_rel,
    absoluteFile = file_abs ~= "" and normalize(file_abs) or nil,
    filetype = vim.bo[bufnr].filetype,
    buftype = vim.bo[bufnr].buftype,
    modified = vim.bo[bufnr].modified,
    profile = M.config.profile,
    cursor = {
      line = cursor_line,
      col = cursor_col,
    },
    symbolPosition = symbol_position and {
      line = symbol_position.line + 1,
      col = symbol_position.character + 1,
    } or nil,
    title = opts.title and opts.title ~= "" and opts.title or nil,
    selection = selection,
    surroundingText = surrounding_text,
    treesitter = get_treesitter_context(bufnr),
    lsp = hover and { hover = hover } or vim.empty_dict(),
    references = references,
    callHierarchy = call_hierarchy,
    diagnostics = get_diagnostics(bufnr),
    outputFile = output_path,
  }
end

function M.save_context(opts)
  opts = opts or {}
  local record = M.collect(opts)
  local output_file = record.outputFile
  record.outputFile = nil
  append_jsonl(output_file, record)
  notify("Saved context to " .. relative_to(output_file, record.cwd), vim.log.levels.INFO)
  return record
end

function M.setup(opts)
  M.config = build_config(opts)

  vim.api.nvim_create_user_command("DomeSaveContext", function(command_opts)
    local ok, err = pcall(M.save_context, {
      title = command_opts.args,
      range = command_opts.range,
      line1 = command_opts.line1,
      line2 = command_opts.line2,
    })
    if not ok then
      notify(tostring(err), vim.log.levels.ERROR)
    end
  end, {
    nargs = "*",
    range = true,
    desc = "Save current Neovim context for Pi/Dome",
  })
end

return M
