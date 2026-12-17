-- AI subscription quota remaining, as on the Samsung TV dashboard
-- (jorgoose/samsung-tv dashboard/usage.js): `omp usage --json --redact` and
-- `agy usage --json`, one meter per subscription filled by its tightest
-- window, amber at <=25%, red at <=10%.

local PROVIDERS = {
	{ id = "anthropic", source = "omp", widget = "claude", short = "Claude", name = "Claude" },
	{ id = "openai-codex", source = "omp", widget = "codex", short = "Codex", name = "Codex" },
	{ id = "opencode-go", source = "omp", widget = "go", short = "Go", name = "OpenCode Go" },
	{ id = "xai-oauth", source = "omp", widget = "grok", short = "Grok", name = "SuperGrok" },
	{ id = "antigravity", source = "agy", widget = "agy", short = "Agy", name = "Antigravity" },
}
local WINDOW_LABELS = { ["5h"] = "5h", ["7d"] = "Week", ["1w"] = "Week", weekly = "Week", monthly = "Month" }
local WINDOW_ORDER = { ["5h"] = 1, Week = 2, Month = 3 }
local POLL_EVERY_S = 120
local STALE_AFTER_MS = 30 * 60000

local function home_bin(candidates)
	local home = tern.getenv("HOME")
	if home == nil then
		return nil
	end
	for _, rel in candidates do
		local path = home .. rel
		if tern.fs.exists(path) then
			return path
		end
	end
	return nil
end

-- An ISO 8601 UTC time (`2026-12-18T21:31:38Z`) as epoch ms, by the
-- days-from-civil algorithm: `os.time` with a table reads local time.
local function epoch_ms(iso)
	if type(iso) ~= "string" then
		return nil
	end
	local y, m, d, hh, mm, ss = string.match(iso, "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)%.?%d*Z$")
	if not ss then
		return nil
	end
	local year, month, day = tonumber(y), tonumber(m), tonumber(d)
	if month <= 2 then
		year -= 1
	end
	local era = year // 400
	local yoe = year - era * 400
	local doy = (153 * (if month > 2 then month - 3 else month + 9) + 2) // 5 + day - 1
	local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	local days = era * 146097 + doe - 719468
	return (days * 86400 + tonumber(hh) * 3600 + tonumber(mm) * 60 + tonumber(ss)) * 1000
end

local function fraction(x)
	if type(x) == "number" and x == x then
		return math.clamp(x, 0, 1)
	end
	return nil
end

-- Windows in a stable order: group by group, 5h before Week before Month.
local function sort_windows(windows)
	for i, w in windows do
		w.order = i
	end
	table.sort(windows, function(a, b)
		if a.group ~= b.group then
			return a.order < b.order
		end
		return (WINDOW_ORDER[a.window] or 9) < (WINDOW_ORDER[b.window] or 9)
	end)
	-- One window per group and label: two caps on one window (Grok's credits
	-- and product limits) keep the tighter.
	local out = {}
	for _, w in windows do
		local last = out[#out]
		if last and last.group == w.group and last.window == w.window then
			if w.remaining < last.remaining then
				out[#out] = w
			end
		else
			table.insert(out, w)
		end
	end
	for _, w in out do
		w.label = if w.group then `{w.group} {w.window}` else w.window
	end
	return out
end

local function parse_omp(doc)
	local result = {}
	for _, report in doc.reports or {} do
		local windows = {}
		for _, limit in report.limits or {} do
			local window = limit.window
			local label = window and WINDOW_LABELS[window.id]
			local remaining = fraction(limit.amount and limit.amount.remainingFraction)
			-- A model-only cap (e.g. Fable) isn't the general Claude limit.
			local general = report.provider ~= "anthropic" or limit.id == "anthropic:5h" or limit.id == "anthropic:7d"
			if label and general and remaining then
				table.insert(windows, {
					window = label,
					remaining = remaining,
					reset = if type(window.resetsAt) == "number" then window.resetsAt else nil,
				})
			end
		end
		if #windows > 0 and type(report.fetchedAt) == "number" then
			result[report.provider] = { windows = sort_windows(windows), at = report.fetchedAt }
		end
	end
	return result
end

-- `agy usage --json`: model groups (Gemini; Claude and GPT), each with its own
-- weekly and 5-hour bucket. A bucket without `remaining_fraction` has no data.
local function parse_agy(doc)
	local groups = doc.command and doc.command.data and doc.command.data.groups
	local windows = {}
	for _, group in groups or {} do
		local name = type(group.name) == "string" and group.name or "Models"
		name = string.gsub(string.gsub(name, "%s+[Mm]odels$", ""), " and ", "/")
		for _, bucket in group.buckets or {} do
			local label = WINDOW_LABELS[bucket.window]
			local remaining = fraction(bucket.remaining_fraction)
			if label and remaining then
				table.insert(windows, { group = name, window = label, remaining = remaining, reset = epoch_ms(bucket.reset_time) })
			end
		end
	end
	if #windows == 0 then
		return {}
	end
	return { antigravity = { windows = sort_windows(windows), at = os.time() * 1000 } }
end

local SOURCES = {
	omp = {
		bin = { "/.local/share/tern/omp/bin/omp", "/.local/bin/omp" },
		args = { "usage", "--no-extensions", "--json", "--redact" },
		parse = parse_omp,
	},
	agy = {
		bin = { "/.local/bin/agy" },
		args = { "usage", "--json" },
		parse = parse_agy,
	},
}
for name, src in SOURCES do
	src.name = name
	src.plans = {} -- provider id -> { windows = { {label, remaining, reset?} }, at = ms }
	src.last_ok = nil -- os.time() of the last good report
	src.last_error = nil
	src.polling = false
	src.missing = false -- no binary: its meters take no room
end
local last_poll = 0 -- os.time() when the last poll started

local function failure(src, result)
	if result.timed_out then
		return `{src.name} usage timed out`
	elseif result.status ~= 0 then
		local out = `{result.stdout or ""}\n{result.stderr or ""}`
		if string.find(string.lower(out), "sign in", 1, true) then
			return `{src.name}: not signed in`
		end
		return `{src.name} usage exited {result.status}`
	end
	return `{src.name}: no quota windows`
end

local function poll_source(src)
	if src.polling then
		return
	end
	local bin = home_bin(src.bin)
	src.missing = bin == nil
	if bin == nil then
		src.last_error = `{src.name} not found`
		return
	end
	src.polling = true
	local argv = { bin }
	for _, a in src.args do
		table.insert(argv, a)
	end
	local started, err = pcall(tern.process.run, argv, { timeout_ms = 30000 }, function(result)
		src.polling = false
		local parsed = nil
		if result.status == 0 then
			local ok, doc = pcall(tern.json.decode, result.stdout)
			if ok and type(doc) == "table" then
				parsed = src.parse(doc)
			end
		end
		if parsed and next(parsed) ~= nil then
			src.plans = parsed
			src.last_ok = os.time()
			src.last_error = nil
		else
			src.last_error = failure(src, result)
		end
		tern.chrome.refresh()
	end)
	if not started then
		src.polling = false
		src.last_error = tostring(err)
	end
end

local function poll()
	last_poll = os.time()
	for _, src in SOURCES do
		poll_source(src)
	end
	tern.chrome.refresh()
end

local function pct(r)
	local left = r * 100
	if left > 0 and left < 1 then
		return "<1%"
	elseif left > 99.5 and left < 100 then
		return ">99%"
	end
	return `{math.round(left)}%`
end

local function tone(r)
	if r <= 0.10 then
		return "error"
	elseif r <= 0.25 then
		return "warn"
	end
	return nil
end

local function countdown(ms)
	local mins = math.ceil(ms / 60000)
	if mins < 60 then
		return `{mins}m`
	elseif mins < 1440 then
		return `{mins // 60}h {mins % 60}m`
	end
	return `{mins // 1440}d {(mins % 1440) // 60}h`
end

local function worst(plan)
	local low = plan.windows[1]
	for _, w in plan.windows do
		if w.remaining < low.remaining then
			low = w
		end
	end
	return low
end

local function status_rows(src, rows)
	if src.last_error then
		table.insert(rows, { label = "Error", text = src.last_error, tone = "warn" })
	end
	local updated = "Never"
	if src.polling then
		updated = "Refreshing…"
	elseif src.last_ok then
		local secs = os.time() - src.last_ok
		updated = if secs < 60 then "Just now" else `{secs // 60}m ago`
	end
	table.insert(rows, { id = "status", label = "Updated", text = updated, actions = { { id = "refresh", label = "Refresh" } } })
	return rows
end

local function render(p)
	local src = SOURCES[p.source]
	local plan = src.plans[p.id]
	if plan == nil then
		if src.missing or src.last_ok then
			return nil -- no such tool, or its report has no such subscription: take no room
		end
		-- No report yet: hold the slot so the bar doesn't jump when one arrives.
		return { text = if src.last_error then `{p.short} –` else `{p.short} …`, tone = "muted", card = status_rows(src, {}) }
	end
	local now_ms = os.time() * 1000
	local w = worst(plan)
	if now_ms - plan.at > STALE_AFTER_MS or (w.reset and w.reset <= now_ms) then
		return {
			text = `{p.short} –`,
			tone = "muted",
			card = status_rows(src, { { label = p.name, text = "Awaiting refresh", tone = "muted" } }),
		}
	end
	local rows = {}
	for _, win in plan.windows do
		table.insert(rows, {
			label = win.label,
			text = if win.reset
				then `{pct(win.remaining)} left · resets in {countdown(win.reset - now_ms)}`
				else `{pct(win.remaining)} left`,
			tone = tone(win.remaining),
		})
	end
	return {
		text = `{p.short} {pct(w.remaining)}`,
		tone = tone(w.remaining),
		value = w.remaining,
		title = `{p.name}: {pct(w.remaining)} of the tightest window left`,
		card = status_rows(src, rows),
	}
end

local ours = {} -- widget id -> provider
for _, p in PROVIDERS do
	ours[p.widget] = p
	tern.chrome.widget(p.widget, {
		name = `{p.name} quota`,
		description = `{p.name} subscription quota remaining ({p.source} usage)`,
		-- Bars first: equal-length bars compare at a glance; 13 px rings don't.
		styles = { "bar", "ring", "text" },
		render = function()
			return render(p)
		end,
	})
end

tern.on("widget_action", function(ev, _cx)
	local p = ours[string.match(ev.widget, "[^/]+$")]
	if p and ev.act == "refresh" then
		poll_source(SOURCES[p.source])
		tern.chrome.refresh()
	end
end)

local function tick()
	if os.time() - last_poll >= POLL_EVERY_S then
		poll()
	end
	tern.chrome.refresh() -- reset countdowns and "Nm ago" move every minute
	tern.timer(60000, tick)
end

poll()
tern.timer(60000, tick)
