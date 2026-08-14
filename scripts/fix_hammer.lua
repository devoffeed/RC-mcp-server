(function()
local Players = game:GetService("Players")
local server = game:GetService("StarterPack").Hammer.Server
local client = game:GetService("StarterPack").Hammer.Client

local function replace(src, from, to)
	local i, j = string.find(src, from, 1, true)
	if i then
		return src:sub(1, i - 1) .. to .. src:sub(j + 1)
	end
	return src, false
end

local oldServerEquip = [[Tool.Equipped:Connect(function(player)
	BlockListEvent:FireClient(player, getNames())
end)]]

local newServerEquip = [[local Players = game:GetService("Players")

Tool.Equipped:Connect(function()
	local character = Tool.Parent
	local player = character and Players:GetPlayerFromCharacter(character)
	if player then
		BlockListEvent:FireClient(player, getNames())
	end
end)

BlockListEvent.OnServerEvent:Connect(function(player)
	if player then
		BlockListEvent:FireClient(player, getNames())
	end
end)]]

local oldClientEquip = [[Tool.Equipped:Connect(function()
	equipped = true
	makeGui()
	updateLabel()
end)]]

local newClientEquip = [[Tool.Equipped:Connect(function()
	equipped = true
	makeGui()
	updateLabel()
	BlockListEvent:FireServer()
end)]]

local s, okS = replace(server.Source, oldServerEquip, newServerEquip)
local c, okC = replace(client.Source, oldClientEquip, newClientEquip)

local results = {}
if okS then
	server.Source = s
	table.insert(results, "server patched")
else
	table.insert(results, "server NOT found")
end
if okC then
	client.Source = c
	table.insert(results, "client patched")
else
	table.insert(results, "client NOT found")
end

return table.concat(results, ", ")
end)()
