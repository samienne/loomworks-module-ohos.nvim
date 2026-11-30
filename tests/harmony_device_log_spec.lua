--- Tests for harmony.device_log / device_log_options
--- (spec/modules/harmony.md §6.1, §6.5; core §11.2): `shell hilog`, no
--- `-L` / `-t`, `-P` only from opts.pid; the hook validates core's
--- merged log options for an app package.

local harmony = require("loomworks.modules.harmony")

local function args_to_str(args)
    return table.concat(args, " ")
end

local function find_pair(args, flag)
    for i = 1, #args - 1 do
        if args[i] == flag then return args[i + 1] end
    end
    return nil
end

--- Find the value of a flag that occurs *after* the `shell hilog`
--- subcommand boundary. The hdc top-level shares some flags with
--- hilog (notably `-t`), so we have to skip hdc's args first.
local function find_hilog_pair(args, flag)
    local in_hilog = false
    for i = 1, #args - 1 do
        if args[i] == "hilog" then in_hilog = true
        elseif in_hilog and args[i] == flag then return args[i + 1] end
    end
    return nil
end

local function contains(args, value)
    for _, a in ipairs(args) do
        if a == value then return true end
        end
    return false
end

describe("harmony.device_log", function()
    local tool_data = { hdc = "/usr/bin/hdc" }

    it("emits hdc shell hilog with no level/type filter by default", function()
        local spec = harmony.device_log(tool_data, "SERIAL123", {})
        assert.equals("/usr/bin/hdc", spec.cmd)
        local s = args_to_str(spec.args)
        assert.is_truthy(s:find("-t SERIAL123"), "has device serial: " .. s)
        assert.is_truthy(s:find("shell hilog"), "invokes shell hilog: " .. s)
        assert.is_nil(find_hilog_pair(spec.args, "-L"),
            "no -L level filter — done client-side on the ring buffer")
        assert.is_nil(find_hilog_pair(spec.args, "-t"),
            "no -t type filter by default — native LOG_CORE traffic must pass through")
    end)

    it("appends -P pid when pid given", function()
        local spec = harmony.device_log(tool_data, "S", { pid = 4321 })
        assert.is_true(contains(spec.args, "-P"))
        assert.is_true(contains(spec.args, "4321"))
    end)

    it("takes the core 0.2.4 shape { pid, options }; options do not reach the command", function()
        local spec = harmony.device_log(tool_data, "S",
            { pid = 77, options = { level = "W", prefilter = "strict", strict_pid = true } })
        assert.same({ "-t", "S", "shell", "hilog", "-P", "77" }, spec.args)
    end)

    it("does not append -P / -T when not given", function()
        local spec = harmony.device_log(tool_data, "S", {})
        assert.is_false(contains(spec.args, "-P"))
        assert.is_false(contains(spec.args, "-T"))
    end)
end)

describe("harmony.device_log_options (core 0.2.4: options passed)", function()
    it("{} resolves the app defaults: level I, prefilter strict, strict_pid", function()
        assert.same({ level = "I", prefilter = "strict", strict_pid = true },
            harmony.device_log_options({}, {}))
    end)

    it("level and prefilter resolve; app-related / all drop -P", function()
        assert.same({ level = "D", prefilter = "app-related", strict_pid = false },
            harmony.device_log_options({}, { level = "d", prefilter = "app-related" }))
        assert.same({ level = "I", prefilter = "all", strict_pid = false },
            harmony.device_log_options({}, { prefilter = "all" }))
        assert.same({ level = "E", prefilter = "strict", strict_pid = true },
            harmony.device_log_options({}, { show = "hilog", level = "E", prefilter = "strict" }))
    end)

    it("is pure: setup values do not leak into a call with options", function()
        harmony.setup({ device_log_level = "F", device_log_strict_pid = false })
        local r = harmony.device_log_options({}, {})
        harmony.setup({ device_log_level = "I", device_log_strict_pid = true })
        assert.same({ level = "I", prefilter = "strict", strict_pid = true }, r)
    end)

    it("refuses an unknown key, naming it and the known ones", function()
        local r, err = harmony.device_log_options({}, { lvl = "W" })
        assert.is_nil(r)
        assert.is_truthy(err:find("unknown option 'lvl'", 1, true), err)
        assert.is_truthy(err:find("known: show, prefilter, level", 1, true), err)
    end)

    it("refuses the options an app package cannot honour", function()
        for k, v in pairs({ tag = "T", proc = "p", grep = "x", exclude = "y", tail = 10 }) do
            local r, err = harmony.device_log_options({}, { [k] = v })
            assert.is_nil(r, k)
            assert.is_truthy(err:find("option '" .. k .. "' does not apply to an app package", 1, true), err)
        end
        local r1, e1 = harmony.device_log_options({}, { prefilter = "pid" })
        assert.is_nil(r1)
        assert.is_truthy(e1:find("prefilter", 1, true), e1)
        local r2, e2 = harmony.device_log_options({}, { show = "both" })
        assert.is_nil(r2)
        assert.is_truthy(e2:find("show", 1, true), e2)
        local r3, e3 = harmony.device_log_options({}, { level = "Q" })
        assert.is_nil(r3)
        assert.is_truthy(e3:find("level", 1, true), e3)
    end)
end)

describe("harmony.device_log_options (core <= 0.2.3: no options)", function()
    it("strict_pid defaults to true", function()
        local opts = harmony.device_log_options({})
        assert.is_true(opts.strict_pid)
    end)

    it("level defaults to I", function()
        local opts = harmony.device_log_options({})
        assert.equals("I", opts.level)
    end)

    it("setup({ device_log_strict_pid = false }) flips the flag", function()
        harmony.setup({ device_log_strict_pid = false })
        assert.is_false(harmony.device_log_options({}).strict_pid)
        -- Restore for subsequent tests.
        harmony.setup({ device_log_strict_pid = true })
    end)
end)

describe("harmony.set_device_log_level", function()
    it("rejects invalid levels", function()
        local ok, err = harmony.set_device_log_level("X")
        assert.is_false(ok)
        assert.is_truthy(err and err:find("invalid level"))
    end)

    it("accepts D|I|W|E|F", function()
        for _, level in ipairs({ "D", "I", "W", "E", "F" }) do
            local ok = harmony.set_device_log_level(level)
            assert.is_true(ok, "should accept level " .. level)
            assert.equals(level, harmony.get_device_log_level())
        end
    end)
end)
