local path = "/usr/lib/openwrt-iac/engine-metrics.py"

local function scrape()
  local handle = io.popen(path .. " 2>/dev/null")
  if not handle then
    return
  end
  for line in handle:lines() do
    local name, labels, value = string.match(line, "^([%w_]+)(.*) ([-%d%.eE+]+)$")
    if name then
      local set = nil
      if labels ~= "" then
        set = {}
        for key, item in string.gmatch(labels, '(%w+)="([^"]*)"') do
          set[key] = item
        end
      end
      local kind = "gauge"
      if string.sub(name, -6) == "_total" then
        kind = "counter"
      end
      metric(name, kind, set, value)
    end
  end
  handle:close()
end

return { scrape = scrape }
