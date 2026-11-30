-- Raw memory access for native engine objects.
--
-- REFramework reads and writes only inside a managed object, so the runtime's own
-- System.Buffer.Memmove copies bytes between a native address and a managed byte array.
-- A wrong address crashes the game: callers must check what they read before writing.
local M = {}

local SCRATCH_BYTES = 0x2000
local SCRATCH_BASE = 0x400   -- working area, far enough from the array header whatever its size
local MAX_BYTES = 0x1000

local scratch = nil
local memmove = nil

local function setup()
    if scratch ~= nil then return end
    local buffer_type = sdk.find_type_definition("System.Buffer")
    for _, method in ipairs(buffer_type and buffer_type:get_methods() or {}) do
        if method:get_name() == "Memmove" and #method:get_param_types() == 3 then memmove = method end
    end
    if memmove == nil then error("System.Buffer.Memmove not found") end
    scratch = sdk.create_managed_array("System.Byte", SCRATCH_BYTES):add_ref_permanent()
end

-- Returns `size` bytes at `address` as a Lua string.
function M.read(address, size)
    setup()
    assert(size <= MAX_BYTES, "read too large")
    memmove:call(nil, scratch:get_address() + SCRATCH_BASE, address, size)
    local bytes = {}
    for i = 0, size - 1 do bytes[#bytes + 1] = string.char(scratch:read_byte(SCRATCH_BASE + i)) end
    return table.concat(bytes)
end

-- Writes the Lua string `data` at `address`.
function M.write(address, data)
    setup()
    assert(#data <= MAX_BYTES, "write too large")
    for i = 1, #data do scratch:write_byte(SCRATCH_BASE + i - 1, data:byte(i)) end
    memmove:call(nil, address, scratch:get_address() + SCRATCH_BASE, #data)
end

function M.hex(data)
    return (data:gsub(".", function(char) return string.format("%02x", char:byte()) end))
end

return M
