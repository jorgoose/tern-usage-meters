-- AI subscription quota remaining, as on the Samsung TV dashboard
-- (jorgoose/samsung-tv dashboard/usage.js): `omp usage --json --redact`,
-- one meter per subscription filled by its tightest window, amber at <=25%, red at <=10%.

local PROVIDERS = {
	{ id = "anthropic", widget = "claude", short = "Claude" },
	{ id = "openai-codex", widget = "codex", short = "Codex" },
	{ id = "opencode-go", widget = "go", short = "Go" },
	{ id = "xai-oauth", widget = "grok", short = "Grok" },
}
local WINDOW_LABELS = { ["5h"] = "5h", ["7d"] = "Week", ["1w"] = "Week", weekly = "Week", monthly = "Month" }
local POLL_EVERY_S = 120
local STALE_AFTER_MS = 30 * 60000

local plans = {} -- provider id -> { windows = { {label, remaining, reset?} }, at = fetchedAt ms }
local last_ok = nil -- os.time() of the last good report
local last_error = nil
local polling = false
local last_poll = 0 -- os.time() when the last poll started

local function omp_path()
	local home = tern.getenv("HOME")
	if home == nil then
		return nil
	end
	for _, path in { home .. "/.local/share/tern/omp/bin/omp", home .. "/.local/bin/omp" } do
		if tern.fs.exists(path) then
			return path
		end
	end
	return nil
end

local function parse(doc)
	local result = {}
	for _, report in doc.reports or {} do
		local windows = {}
		for _, limit in report.limits or {} do
			local window = limit.window
			local label = window and WINDOW_LABELS[window.id]
			local remaining = limit.amount and limit.amount.remainingFraction
			-- A model-only cap (e.g. Fable) isn't the general Claude limit.
			local general = report.provider ~= "anthropic" or limit.id == "anthropic:5h" or limit.id == "anthropic:7d"
			if label and general and type(remaining) == "number" and remaining == remaining then
				local win = {
					label = label,
					remaining = math.clamp(remaining, 0, 1),
					reset = if type(window.resetsAt) == "number" then window.resetsAt else nil,
				}
				-- Two caps on one window (Grok's credits and product limits): keep the tighter.
				local dup = nil
				for i, have in windows do
					if have.label == label then
						dup = i
						break
					end
				end
				if dup == nil then
					table.insert(windows, win)
				elseif win.remaining < windows[dup].remaining then
					windows[dup] = win
				end
			end
		end
		if #windows > 0 and type(report.fetchedAt) == "number" then
			result[report.provider] = { windows = windows, at = report.fetchedAt }
		end
	end
	return result
end

local function poll()
	if polling then
		return
	end
	local omp = omp_path()
	if omp == nil then
		last_error = "omp not found"
		tern.chrome.refresh()
		return
	end
	polling = true
	last_poll = os.time()
	local started, err = pcall(tern.process.run, { omp, "usage", "--no-extensions", "--json", "--redact" }, { timeout_ms = 30000 }, function(result)
		polling = false
		local parsed = nil
		if result.status == 0 then
			local ok, doc = pcall(tern.json.decode, result.stdout)
			if ok and type(doc) == "table" then
				parsed = parse(doc)
			end
		end
		if parsed and next(parsed) ~= nil then
			plans = parsed
			last_ok = os.time()
			last_error = nil
		elseif result.timed_out then
			last_error = "omp usage timed out"
		elseif result.status ~= 0 then
			last_error = `omp usage exited {result.status}`
		else
			last_error = "no subscription windows"
		end
		tern.chrome.refresh()
	end)
	if not started then
		polling = false
		last_error = tostring(err)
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

local function status_rows(rows)
	if last_error then
		table.insert(rows, { label = "Error", text = last_error, tone = "warn" })
	end
	local updated = "Never"
	if polling then
		updated = "Refreshing…"
	elseif last_ok then
		local secs = os.time() - last_ok
		updated = if secs < 60 then "Just now" else `{secs // 60}m ago`
	end
	table.insert(rows, { id = "status", label = "Updated", text = updated, actions = { { id = "refresh", label = "Refresh" } } })
	return rows
end

local function render(p)
	local plan = plans[p.id]
	if plan == nil then
		if last_ok then
			return nil -- the report has no such subscription: take no room in the bar
		end
		-- No report yet: hold the slot so the bar doesn't jump when one arrives.
		return { text = if last_error then `{p.short} –` else `{p.short} …`, tone = "muted", card = status_rows({}) }
	end
	local now_ms = os.time() * 1000
	local w = worst(plan)
	if now_ms - plan.at > STALE_AFTER_MS or (w.reset and w.reset <= now_ms) then
		return {
			text = `{p.short} –`,
			tone = "muted",
			card = status_rows({ { label = p.short, text = "Awaiting refresh", tone = "muted" } }),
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
		title = `{p.short}: {pct(w.remaining)} of the tightest window left`,
		card = status_rows(rows),
	}
end

local is_ours = {}
for _, p in PROVIDERS do
	is_ours[p.widget] = true
	tern.chrome.widget(p.widget, {
		name = `{p.short} quota`,
		description = `{p.short} subscription quota remaining (omp usage)`,
		-- Bars first: equal-length bars compare at a glance; 13 px rings don't.
		styles = { "bar", "ring", "text" },
		render = function()
			return render(p)
		end,
	})
end

tern.on("widget_action", function(ev, _cx)
	if is_ours[string.match(ev.widget, "[^/]+$")] and ev.act == "refresh" then
		poll()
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
