(function()
local ServerStorage = game:GetService("ServerStorage")
local StarterPack = game:GetService("StarterPack")

local serverScript = [[
local Tool = script.Parent
local PlaceEvent = Tool:WaitForChild("PlaceEvent")
local BlockListEvent = Tool:WaitForChild("BlockListEvent")
local ServerStorage = game:GetService("ServerStorage")
local Blocks = ServerStorage:WaitForChild("blocks")

local MAX_DIST = 150

local function getNames()
	local names = {}
	for _, child in ipairs(Blocks:GetChildren()) do
		if child:IsA("BasePart") then
			table.insert(names, child.Name)
		end
	end
	return names
end

Tool.Equipped:Connect(function(player)
	BlockListEvent:FireClient(player, getNames())
end)

PlaceEvent.OnServerEvent:Connect(function(player, blockName, hitPosition, hitNormal, hitPart)
	if not player then return end
	if typeof(hitPosition) ~= "Vector3" or typeof(hitNormal) ~= "Vector3" then return end
	hitNormal = hitNormal.Unit
	if hitNormal.Magnitude < 0.5 then return end

	local character = player.Character
	if not character then return end
	local root = character:FindFirstChild("HumanoidRootPart")
	if not root then return end
	if (hitPosition - root.Position).Magnitude > MAX_DIST then return end

	local block = Blocks:FindFirstChild(blockName)
	if not block or not block:IsA("BasePart") then return end

	local clone = block:Clone()
	local size = clone.Size
	local offset = (size.X * math.abs(hitNormal.X) + size.Y * math.abs(hitNormal.Y) + size.Z * math.abs(hitNormal.Z)) / 2
	local pos = hitPosition + hitNormal * offset

	local rotation = CFrame.new()
	if hitPart and hitPart:IsA("BasePart") and hitPart.Parent then
		rotation = hitPart.CFrame.Rotation
	end

	clone.CFrame = rotation + pos
	clone.Anchored = false
	clone.Parent = workspace

	if hitPart and hitPart:IsA("BasePart") and hitPart.Parent then
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = hitPart
		weld.Part1 = clone
		weld.Parent = clone
	end
end)
]]

local clientScript = [[
local Tool = script.Parent
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local Player = Players.LocalPlayer

local PlaceEvent = Tool:WaitForChild("PlaceEvent")
local BlockListEvent = Tool:WaitForChild("BlockListEvent")

local blocks = {}
local selectedIndex = 1
local equipped = false
local gui, label

local function makeGui()
	if gui then return end
	gui = Instance.new("ScreenGui")
	gui.Name = "HammerGUI"
	gui.ResetOnSpawn = false
	gui.Parent = Player:WaitForChild("PlayerGui")

	local frame = Instance.new("Frame")
	frame.AnchorPoint = Vector2.new(0.5, 1)
	frame.Position = UDim2.new(0.5, 0, 1, -16)
	frame.Size = UDim2.new(0, 280, 0, 42)
	frame.BackgroundColor3 = Color3.fromRGB(20, 20, 25)
	frame.BackgroundTransparency = 0.35
	frame.BorderSizePixel = 0
	frame.Parent = gui

	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 10)
	corner.Parent = frame

	label = Instance.new("TextLabel")
	label.Size = UDim2.new(1, 0, 1, 0)
	label.BackgroundTransparency = 1
	label.TextColor3 = Color3.fromRGB(255, 255, 255)
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	label.Parent = frame
end

local function updateLabel()
	if label then
		local n = blocks[selectedIndex] or "..."
		label.Text = "[" .. selectedIndex .. "/" .. #blocks .. "] " .. n
	end
end

local function selectNext()
	if #blocks == 0 then return end
	selectedIndex = selectedIndex % #blocks + 1
	updateLabel()
end

local function selectPrev()
	if #blocks == 0 then return end
	selectedIndex = selectedIndex - 1
	if selectedIndex < 1 then selectedIndex = #blocks end
	updateLabel()
end

local function raycast()
	local camera = workspace.CurrentCamera
	if not camera then return nil end
	local mousePos = UserInputService:GetMouseLocation()
	local ray = camera:ViewportPointToRay(mousePos.X, mousePos.Y)
	local params = RaycastParams.new()
	params.FilterType = Enum.RaycastFilterType.Exclude
	params.FilterDescendantsInstances = { Player.Character, Tool }
	return workspace:Raycast(ray.Origin, ray.Direction * 150, params)
end

local function onActivated()
	if not equipped or #blocks == 0 then return end
	local result = raycast()
	if not result then return end
	local blockName = blocks[selectedIndex]
	PlaceEvent:FireServer(blockName, result.Position, result.Normal, result.Instance)
end

Tool.Activated:Connect(onActivated)

Tool.Equipped:Connect(function()
	equipped = true
	makeGui()
	updateLabel()
end)

Tool.Unequipped:Connect(function()
	equipped = false
	if gui then gui:Destroy() gui = nil end
end)

UserInputService.InputBegan:Connect(function(input, gpe)
	if gpe or not equipped then return end
	if input.KeyCode == Enum.KeyCode.Q then selectNext() end
	if input.KeyCode == Enum.KeyCode.E then selectPrev() end
end)

UserInputService.InputChanged:Connect(function(input, gpe)
	if gpe or not equipped then return end
	if input.UserInputType == Enum.UserInputType.MouseWheel then
		if input.Position.Z > 0 then selectNext() elseif input.Position.Z < 0 then selectPrev() end
	end
end)

BlockListEvent.OnClientEvent:Connect(function(names)
	blocks = names
	selectedIndex = 1
	updateLabel()
end)
]]

local tool = Instance.new("Tool")
tool.Name = "Hammer"

local handle = Instance.new("Part")
handle.Name = "Handle"
handle.Size = Vector3.new(0.4, 1.5, 0.4)
handle.Color = Color3.fromRGB(139, 90, 43)
handle.Material = Enum.Material.Wood
handle.CFrame = CFrame.new(0, 0, 0)
handle.Parent = tool

local head = Instance.new("Part")
head.Name = "Head"
head.Size = Vector3.new(0.9, 0.4, 1.1)
head.Color = Color3.fromRGB(125, 125, 130)
head.Material = Enum.Material.Metal
head.CFrame = CFrame.new(0, 0.95, 0)
head.Parent = tool

local weld = Instance.new("WeldConstraint")
weld.Part0 = handle
weld.Part1 = head
weld.Parent = head

local placeEvent = Instance.new("RemoteEvent")
placeEvent.Name = "PlaceEvent"
placeEvent.Parent = tool

local blockListEvent = Instance.new("RemoteEvent")
blockListEvent.Name = "BlockListEvent"
blockListEvent.Parent = tool

local server = Instance.new("Script")
server.Name = "Server"
server.Source = serverScript
server.Parent = tool

local client = Instance.new("LocalScript")
client.Name = "Client"
client.Source = clientScript
client.Parent = tool

tool.Parent = StarterPack

return "created " .. tool:GetFullName()
end)()
