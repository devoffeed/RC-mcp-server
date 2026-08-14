(function()
local StarterPack = game:GetService("StarterPack")

local serverSrc = [[local Tool = script.Parent
local RemoveEvent = Tool:WaitForChild("RemoveEvent")
local Players = game:GetService("Players")
local workspace = game:GetService("Workspace")

local MAX_DIST = 150

local function isInBuilt(target)
	local cur = target
	while cur do
		if cur.Parent == workspace and cur.Name == "Built" then
			return true
		end
		cur = cur.Parent
	end
	return false
end

RemoveEvent.OnServerEvent:Connect(function(player, target)
	if not player then return end
	if not target or not (target:IsA("BasePart") or target:IsA("Model")) then return end
	if not target:IsDescendantOf(workspace) then return end
	if not isInBuilt(target) then return end

	local character = player.Character
	if not character then return end
	local root = character:FindFirstChild("HumanoidRootPart")
	if not root then return end
	if (target:GetPivot().Position - root.Position).Magnitude > MAX_DIST then return end

	target:Destroy()
	print("removed " .. target.Name)
end)]]

local clientSrc = [[local Tool = script.Parent
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local Player = Players.LocalPlayer

local RemoveEvent = Tool:WaitForChild("RemoveEvent")

local equipped = false
local currentHighlight

local function setHighlight(target)
	if not currentHighlight then
		currentHighlight = Instance.new("Highlight")
		currentHighlight.FillColor = Color3.fromRGB(255, 60, 60)
		currentHighlight.FillTransparency = 0.5
		currentHighlight.OutlineColor = Color3.fromRGB(255, 0, 0)
		currentHighlight.OutlineTransparency = 0
	end
	currentHighlight.Parent = target or nil
end

local function findDeletable(hitPart)
	local cur = hitPart
	while cur do
		if cur.Parent and cur.Parent.Parent == workspace and cur.Parent.Name == "Built" then
			return cur
		end
		cur = cur.Parent
	end
	return nil
end

local function raycast()
	local camera = workspace.CurrentCamera
	if not camera then return nil end
	local mousePos = UserInputService:GetMouseLocation()
	local ray = camera:ViewportPointToRay(mousePos.X, mousePos.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	local exclude = { Tool }
	for _, p in ipairs(Players:GetPlayers()) do
		if p.Character then table.insert(exclude, p.Character) end
	end
	params.FilterDescendantsInstances = exclude
	return workspace:Raycast(ray.Origin, ray.Direction * 150, params)
end

Tool.Activated:Connect(function()
	if not equipped then return end
	local result = raycast()
	if not result or not result.Instance then return end
	local target = findDeletable(result.Instance)
	if target then
		RemoveEvent:FireServer(target)
	end
end)

Tool.Equipped:Connect(function()
	equipped = true
end)

Tool.Unequipped:Connect(function()
	equipped = false
	setHighlight(nil)
end)

game:GetService("RunService").RenderStepped:Connect(function()
	if not equipped then return end
	local result = raycast()
	if not result or not result.Instance then
		setHighlight(nil)
		return
	end
	local target = findDeletable(result.Instance)
	if target then
		setHighlight(target)
	else
		setHighlight(nil)
	end
end)]]

local tool = StarterPack:FindFirstChild("Remover")
if not tool then
	tool = Instance.new("Tool")
	tool.Name = "Remover"
	tool.RequiresHandle = false
	tool.Parent = StarterPack
end

local removeEvent = tool:FindFirstChild("RemoveEvent")
if not removeEvent then
	removeEvent = Instance.new("RemoteEvent")
	removeEvent.Name = "RemoveEvent"
	removeEvent.Parent = tool
end

local server = tool:FindFirstChild("Server")
if not server then
	server = Instance.new("Script")
	server.Name = "Server"
	server.Parent = tool
end
server.Source = serverSrc

local client = tool:FindFirstChild("Client")
if not client then
	client = Instance.new("LocalScript")
	client.Name = "Client"
	client.Parent = tool
end
client.Source = clientSrc

return "created"
end)()
