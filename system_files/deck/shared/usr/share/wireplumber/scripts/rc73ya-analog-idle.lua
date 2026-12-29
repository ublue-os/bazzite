-- SPDX-License-Identifier: MIT
-- Release idle speakers on the RC73YA only while HDMI is the default output.
local analog_name = "alsa_output.pci-0000_04_00.6.analog-stereo"
local defaults = Plugin.find("default-nodes-api")
local sinks = ObjectManager {
  Interest {
    type = "node",
    Constraint { "media.class", "=", "Audio/Sink", type = "pw-global" },
  }
}

local function idle_on_hdmi()
  local selected = defaults:call("get-default-node", "Audio/Sink")
  local analog, hdmi
  for node in sinks:iterate() do
    local name = node.properties["node.name"] or ""
    if node["bound-id"] == selected and name:match("^alsa_output%..+%.hdmi%-") then
      hdmi = node
    elseif name == analog_name and node.state == "idle" then
      analog = node
    end
  end
  return analog, hdmi
end

local timer, pending_analog, pending_hdmi
local function update()
  local analog, hdmi = idle_on_hdmi()
  if timer and pending_analog == analog and pending_hdmi == hdmi then
    return
  end
  if timer then
    timer:destroy()
    timer, pending_analog, pending_hdmi = nil, nil, nil
  end
  if analog and hdmi then
    pending_analog, pending_hdmi = analog, hdmi
    timer = Core.timeout_add(5000, function()
      timer, pending_analog, pending_hdmi = nil, nil, nil
      local current, selected = idle_on_hdmi()
      if current == analog and selected == hdmi then
        analog:send_command("Suspend")
      end
      return false
    end)
  end
end

sinks:connect("object-added", function(_, node)
  if node.properties["node.name"] == analog_name then
    node:connect("state-changed", update)
  end
end)
sinks:connect("objects-changed", update)
defaults:connect("changed", update)
sinks:activate()
