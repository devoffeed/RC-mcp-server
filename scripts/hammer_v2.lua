(function()
local hammer = game:GetService("StarterPack").Hammer

local serverSrc = [[local Tool = script.Parent
local PlaceEvent = Tool:WaitForChild("PlaceEvent")
local BlockListEvent = Tool:WaitForChild("BlockListEvent")
local Players = game:GetService("Players")
local ServerStorage = game:GetService("ServerStorage")
local Blocks = ServerStorage:WaitForChild("blocks")

local MAX_DIST = 150
local MAX_BLOCKS = 300

local function itemColor(item)
	if item:IsA("Model") then
		local primary = item.PrimaryPart or item:FindFirstChildWhichIsA("BasePart")
		if primary then return primary.Color end
		return Color3.new(0.6, 0.6, 0.6)
	end
	return item.Color
end

local function getNames()
	local names = {}
	for _, child in ipairs(Blocks:GetChildren()) do
		if child:IsA("BasePart") or child:IsA("Model") then
			local c = itemColor(child)
			table.insert(names, { name = child.Name, color = { r = c.R, g = c.G, b = c.B }, instance = child })
		end
	end
	return names
end

local function getBuilt()
	local built = workspace:FindFirstChild("Built")
	if not built then
		built = Instance.new("Folder")
		built.Name = "Built"
		built.Parent = workspace
	end
	return built
end

local function isCharacterPart(part)
	local model = part:FindFirstAncestorOfClass("Model")
	return model ~= nil and Players:GetPlayerFromCharacter(model) ~= nil
end

local function enforceCap()
	local built = workspace:FindFirstChild("Built")
	if not built then return end
	local kids = built:GetChildren()
	while #kids > MAX_BLOCKS do
		kids[1]:Destroy()
		table.remove(kids, 1)
	end
end

Tool.Equipped:Connect(function()
	local character = Tool.Parent
	local player = character and Players:GetPlayerFromCharacter(character)
	if player then
		print("hammer server equipped " .. player.Name)
		BlockListEvent:FireClient(player, getNames())
	end
end)

BlockListEvent.OnServerEvent:Connect(function(player)
	if player then
		BlockListEvent:FireClient(player, getNames())
	end
end)

PlaceEvent.OnServerEvent:Connect(function(player, blockName, hitPosition, hitNormal, hitPart, yawRad, flipRad)
	if not player then return end
	if typeof(hitPosition) ~= "Vector3" or typeof(hitNormal) ~= "Vector3" then return end
	hitNormal = hitNormal.Unit
	if hitNormal.Magnitude < 0.5 then return end
	yawRad = tonumber(yawRad) or 0
	flipRad = tonumber(flipRad) or 0

	local character = player.Character
	if not character then return end
	local root = character:FindFirstChild("HumanoidRootPart")
	if not root then return end
	if (hitPosition - root.Position).Magnitude > MAX_DIST then return end

	if hitPart and hitPart:IsA("BasePart") and isCharacterPart(hitPart) then
		hitPart = nil
	end

	local block = Blocks:FindFirstChild(blockName)
	if not block or not (block:IsA("BasePart") or block:IsA("Model")) then return end

	local clone = block:Clone()
	local size = block:IsA("Model") and block:GetExtentsSize() or block.Size
	local offset = (size.X * math.abs(hitNormal.X) + size.Y * math.abs(hitNormal.Y) + size.Z * math.abs(hitNormal.Z)) / 2
	local pos = hitPosition + hitNormal * offset

	local rotation = CFrame.new()
	if hitPart and hitPart:IsA("BasePart") and hitPart.Parent then
		rotation = hitPart.CFrame.Rotation
	end
	if yawRad ~= 0 then
		rotation = rotation * CFrame.Angles(0, yawRad, 0)
	end
	if flipRad ~= 0 then
		rotation = rotation * CFrame.Angles(flipRad, 0, 0)
	end

	local anchored = hitPart and hitPart:IsA("BasePart") and hitPart.Anchored
	if not anchored then anchored = true end

	if clone:IsA("Model") then
		clone:PivotTo(rotation + pos)
		for _, p in ipairs(clone:GetDescendants()) do
			if p:IsA("BasePart") then
				p.Transparency = 0
				p.CanCollide = true
				p.CastShadow = true
				p.Anchored = anchored
			end
		end
		clone.Parent = getBuilt()
	else
		clone.CFrame = rotation + pos
		clone.Transparency = 0
		clone.CanCollide = true
		clone.CastShadow = true
		clone.Anchored = anchored
		clone.Parent = getBuilt()
	end

	if hitPart and hitPart:IsA("BasePart") and hitPart.Parent then
		local target = clone:IsA("Model") and clone.PrimaryPart or clone
		if target then
			local weld = Instance.new("WeldConstraint")
			weld.Part0 = hitPart
			weld.Part1 = target
			weld.Parent = target
		end
	end

	enforceCap()
end)]]

local clientSrc = [[local Tool = script.Parent
local Players = game:GetService("Players")
local UserInputService = game:GetService("UserInputService")
local Player = Players.LocalPlayer

local PlaceEvent = Tool:WaitForChild("PlaceEvent")
local BlockListEvent = Tool:WaitForChild("BlockListEvent")

local blocks = {}
local selectedIndex = 1
local equipped = false
local panelOpen = true
local gui
local rows = {}
local selectedRow
local itemRot = {}
local itemFlip = {}
local previewDirty = false
local previewModel
local suppressActivate = false

local function currentRot()
	return itemRot[selectedIndex] or 0
end

local function currentFlip()
	return itemFlip[selectedIndex] or 0
end

local function normalizeRot(deg)
	return ((deg + 540) % 360) - 180
end

local function clearPreview()
	if previewModel then
		previewModel:Destroy()
		previewModel = nil
	end
end

local function markPreviewDirty()
	previewDirty = true
end

local function updateLabel()
	local n = blocks[selectedIndex] and blocks[selectedIndex].name or "..."
	if gui then
		local f = currentFlip() == 180 and "F" or "-"
		gui.Bottom.Text = "[" .. selectedIndex .. "/" .. #blocks .. "] " .. n .. "  R:" .. currentRot() .. "° T:" .. f
	end
end

local function addRotMarker(target)
	local primary = target:IsA("Model") and (target.PrimaryPart or target:FindFirstChildWhichIsA("BasePart")) or target
	if not primary then return end
	local size = target:IsA("Model") and target:GetExtentsSize() or target.Size
	local top = (size.Y / 2) + 0.2
	local length = math.max(1, size.Z * 0.9)

	local function mkPart(cf, sz)
		local p = Instance.new("Part")
		p.Anchored = true
		p.CanCollide = false
		p.CanQuery = false
		p.CanTouch = false
		p.Material = Enum.Material.Neon
		p.Color = Color3.fromRGB(255, 40, 40)
		p.Size = sz
		p.CFrame = cf
		p.Parent = primary
		return p
	end

	local shaft = mkPart(primary.CFrame * CFrame.new(0, top, length / 2) * CFrame.Angles(math.rad(90), 0, 0), Vector3.new(0.14, length, 0.14))
	local head = mkPart(primary.CFrame * CFrame.new(0, top, length + 0.08), Vector3.new(0.32, 0.32, 0.32))

	for _, m in ipairs({ shaft, head }) do
		local weld = Instance.new("WeldConstraint")
		weld.Part0 = primary
		weld.Part1 = m
		weld.Parent = m
	end
end

local function rotateItem(delta)
	if #blocks == 0 then return end
	itemRot[selectedIndex] = normalizeRot((itemRot[selectedIndex] or 0) + delta)
	markPreviewDirty()
	updateLabel()
	print("HAMMER rotate yaw=" .. itemRot[selectedIndex])
end

local function flipItem()
	if #blocks == 0 then return end
	itemFlip[selectedIndex] = itemFlip[selectedIndex] == 180 and 0 or 180
	markPreviewDirty()
	updateLabel()
	print("HAMMER flip=" .. itemFlip[selectedIndex])
end

local function rebuildPreview()
	clearPreview()
	previewDirty = false
	if not equipped or #blocks == 0 then return end
	local info = blocks[selectedIndex]
	if not info or not info.instance then return end
	local clone = info.instance:Clone()
	if clone:IsA("Model") then
		for _, p in ipairs(clone:GetDescendants()) do
			if p:IsA("BasePart") then
				p.Transparency = 0.5
				p.CanCollide = false
				p.CanQuery = false
				p.CanTouch = false
				p.Anchored = true
			end
		end
	else
		clone.Transparency = 0.5
		clone.CanCollide = false
		clone.CanQuery = false
		clone.CanTouch = false
		clone.Anchored = true
	end
	clone.Parent = workspace
	addRotMarker(clone)
	previewModel = clone
end

local function positionPreview()
	if not previewModel then return end
	local result = raycast()
	if not result then
		previewModel.Visible = false
		return
	end
	previewModel.Visible = true
	local info = blocks[selectedIndex]
	if not info or not info.instance then return end
	local inst = info.instance
	local size = inst:IsA("Model") and inst:GetExtentsSize() or inst.Size
	local offset = (size.X * math.abs(result.Normal.X) + size.Y * math.abs(result.Normal.Y) + size.Z * math.abs(result.Normal.Z)) / 2
	local pos = result.Position + result.Normal * offset
	local yaw = currentRot()
	local rotation = CFrame.new()
	if result.Instance and result.Instance:IsA("BasePart") and result.Instance.Parent then
		rotation = result.Instance.CFrame.Rotation
	end
	if yaw ~= 0 then rotation = rotation * CFrame.Angles(0, math.rad(yaw), 0) end
	local flip = currentFlip()
	if flip ~= 0 then rotation = rotation * CFrame.Angles(math.rad(flip), 0, 0) end
	if previewModel:IsA("Model") then
		previewModel:PivotTo(rotation + pos)
	else
		previewModel.CFrame = rotation + pos
	end
end

local function updateSelection()
	if selectedRow then
		selectedRow.BackgroundColor3 = Color3.fromRGB(40, 40, 50)
	end
	local row = rows[selectedIndex]
	if row then
		row.BackgroundColor3 = Color3.fromRGB(0, 122, 255)
		selectedRow = row
	end
	updateLabel()
end

local function rebuildList()
	if not gui then return end
	for _, b in pairs(rows) do b:Destroy() end
	rows = {}
	selectedRow = nil

	local list = gui.Panel.List
	local y = 0
	for i, info in ipairs(blocks) do
		local btn = Instance.new("TextButton")
		btn.Position = UDim2.new(0, 6, 0, y)
		btn.Size = UDim2.new(1, -12, 0, 32)
		btn.BackgroundColor3 = Color3.fromRGB(40, 40, 50)
		btn.BorderSizePixel = 0
		btn.Text = info.name
		btn.TextXAlignment = Enum.TextXAlignment.Center
		btn.TextColor3 = Color3.fromRGB(255, 255, 255)
		btn.Font = Enum.Font.Gotham
		btn.TextScaled = true
		btn.Parent = list

		local swatch = Instance.new("Frame")
		swatch.AnchorPoint = Vector2.new(0, 0.5)
		swatch.Position = UDim2.new(0, 4, 0.5, 0)
		swatch.Size = UDim2.new(0, 18, 0, 18)
		swatch.BackgroundColor3 = Color3.fromRGB(info.color.r * 255, info.color.g * 255, info.color.b * 255)
		swatch.BorderSizePixel = 0
		swatch.Parent = btn

		local sc = Instance.new("UICorner")
		sc.CornerRadius = UDim.new(0, 4)
		sc.Parent = swatch

		local bcorner = Instance.new("UICorner")
		bcorner.CornerRadius = UDim.new(0, 7)
		bcorner.Parent = btn

		local idx = i
		btn.Activated:Connect(function()
			selectedIndex = idx
			markPreviewDirty()
			updateSelection()
		end)

		rows[i] = btn
		y = y + 36
	end
	list.CanvasSize = UDim2.new(0, 0, 0, y)
	updateSelection()
end

local function togglePanel()
	if not gui then return end
	panelOpen = not panelOpen
	gui.Panel.Visible = panelOpen
	gui.Toggle.Visible = not panelOpen
end

local function makeGui()
	if gui then return end
	gui = Instance.new("ScreenGui")
	gui.Name = "HammerGUI"
	gui.ResetOnSpawn = false
	gui.IgnoreGuiInset = true
	gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
	gui.Parent = Player:WaitForChild("PlayerGui")

	local panel = Instance.new("Frame")
	panel.Name = "Panel"
	panel.AnchorPoint = Vector2.new(0, 0.5)
	panel.Position = UDim2.new(0, 8, 0.5, 0)
	panel.Size = UDim2.new(0, 176, 0.75, 0)
	panel.BackgroundColor3 = Color3.fromRGB(18, 18, 22)
	panel.BackgroundTransparency = 0.22
	panel.BorderSizePixel = 0
	panel.Parent = gui

	local pcorner = Instance.new("UICorner")
	pcorner.CornerRadius = UDim.new(0, 12)
	pcorner.Parent = panel

	local header = Instance.new("Frame")
	header.Name = "Header"
	header.Size = UDim2.new(1, 0, 0, 34)
	header.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
	header.BorderSizePixel = 0
	header.Parent = panel

	local hcorner = Instance.new("UICorner")
	hcorner.CornerRadius = UDim.new(0, 12)
	hcorner.Parent = header

	local title = Instance.new("TextLabel")
	title.Size = UDim2.new(1, -34, 1, 0)
	title.BackgroundTransparency = 1
	title.Text = "BLOCKS"
	title.TextColor3 = Color3.fromRGB(255, 255, 255)
	title.TextScaled = true
	title.Font = Enum.Font.GothamBold
	title.Parent = header

	local closeBtn = Instance.new("TextButton")
	closeBtn.Name = "Close"
	closeBtn.AnchorPoint = Vector2.new(1, 0.5)
	closeBtn.Position = UDim2.new(1, -4, 0.5, 0)
	closeBtn.Size = UDim2.new(0, 26, 0, 26)
	closeBtn.BackgroundColor3 = Color3.fromRGB(60, 60, 70)
	closeBtn.BorderSizePixel = 0
	closeBtn.Text = "x"
	closeBtn.TextColor3 = Color3.fromRGB(255, 255, 255)
	closeBtn.TextScaled = true
	closeBtn.Font = Enum.Font.GothamBold
	closeBtn.Parent = header

	local cc = Instance.new("UICorner")
	cc.CornerRadius = UDim.new(0, 6)
	cc.Parent = closeBtn
	closeBtn.Activated:Connect(togglePanel)

	local list = Instance.new("ScrollingFrame")
	list.Name = "List"
	list.Position = UDim2.new(0, 0, 0, 38)
	list.Size = UDim2.new(1, 0, 1, -42)
	list.BackgroundTransparency = 1
	list.BorderSizePixel = 0
	list.ScrollBarThickness = 4
	list.ScrollBarImageColor3 = Color3.fromRGB(130, 130, 130)
	list.AutomaticCanvasSize = Enum.AutomaticSize.None
	list.CanvasSize = UDim2.new(0, 0, 0, 0)
	list.Parent = panel

	local toggle = Instance.new("TextButton")
	toggle.Name = "Toggle"
	toggle.AnchorPoint = Vector2.new(0, 0.5)
	toggle.Position = UDim2.new(0, 8, 0.5, 0)
	toggle.Size = UDim2.new(0, 36, 0, 64)
	toggle.BackgroundColor3 = Color3.fromRGB(30, 30, 38)
	toggle.BackgroundTransparency = 0.25
	toggle.BorderSizePixel = 0
	toggle.Text = ">"
	toggle.TextColor3 = Color3.fromRGB(255, 255, 255)
	toggle.TextScaled = true
	toggle.Font = Enum.Font.GothamBold
	toggle.Visible = false
	toggle.Parent = gui

	local tc = Instance.new("UICorner")
	tc.CornerRadius = UDim.new(0, 8)
	tc.Parent = toggle
	toggle.Activated:Connect(togglePanel)

	local bottom = Instance.new("TextLabel")
	bottom.Name = "Bottom"
	bottom.AnchorPoint = Vector2.new(0.5, 1)
	bottom.Position = UDim2.new(0.5, 0, 1, -16)
	bottom.Size = UDim2.new(0, 280, 0, 40)
	bottom.BackgroundColor3 = Color3.fromRGB(20, 20, 25)
	bottom.BackgroundTransparency = 0.35
	bottom.BorderSizePixel = 0
	bottom.TextColor3 = Color3.fromRGB(255, 255, 255)
	bottom.TextScaled = true
	bottom.Font = Enum.Font.GothamBold
	bottom.Parent = gui

	local bcorner2 = Instance.new("UICorner")
	bcorner2.CornerRadius = UDim.new(0, 10)
	bcorner2.Parent = bottom

	local rotFrame = Instance.new("Frame")
	rotFrame.Name = "RotFrame"
	rotFrame.AnchorPoint = Vector2.new(1, 1)
	rotFrame.Position = UDim2.new(1, -16, 1, -16)
	rotFrame.Size = UDim2.new(0, 140, 0, 64)
	rotFrame.BackgroundTransparency = 1
	rotFrame.Parent = gui

	local function makeRotBtn(x, label, onClick)
		local b = Instance.new("TextButton")
		b.Position = UDim2.new(0, x, 0, 0)
		b.Size = UDim2.new(0, 64, 0, 64)
		b.BackgroundColor3 = Color3.fromRGB(35, 35, 45)
		b.BackgroundTransparency = 0.25
		b.BorderSizePixel = 0
		b.Text = label
		b.TextColor3 = Color3.fromRGB(255, 255, 255)
		b.Font = Enum.Font.GothamBold
		b.TextScaled = true
		b.Parent = rotFrame
		local bc = Instance.new("UICorner")
		bc.CornerRadius = UDim.new(0, 12)
		bc.Parent = b
		b.Activated:Connect(function()
			suppressActivate = true
			onClick()
			task.delay(0.2, function() suppressActivate = false end)
		end)
		return b
	end
	makeRotBtn(0, "T", flipItem)
	makeRotBtn(76, "R", function() rotateItem(90) end)
end

local function selectNext()
	if #blocks == 0 then return end
	selectedIndex = selectedIndex % #blocks + 1
	markPreviewDirty()
	updateSelection()
end

local function selectPrev()
	if #blocks == 0 then return end
	selectedIndex = selectedIndex - 1
	if selectedIndex < 1 then selectedIndex = #blocks end
	markPreviewDirty()
	updateSelection()
end

local function isOverGui()
	local mousePos = UserInputService:GetMouseLocation()
	local pg = Player:FindFirstChild("PlayerGui")
	if pg then
		return #pg:GetGuiObjectsAtPosition(mousePos.X, mousePos.Y) > 0
	end
	return false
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

local function onActivated()
	if not equipped or #blocks == 0 then return end
	if suppressActivate then return end
	if isOverGui() then return end
	local result = raycast()
	if not result then return end
	local info = blocks[selectedIndex]
	PlaceEvent:FireServer(info.name, result.Position, result.Normal, result.Instance, math.rad(currentRot()), math.rad(currentFlip()))
end

Tool.Activated:Connect(onActivated)

Tool.Equipped:Connect(function()
	equipped = true
	print("HAMMER client equipped")
	makeGui()
	rebuildList()
	markPreviewDirty()
	BlockListEvent:FireServer()
end)

Tool.Unequipped:Connect(function()
	equipped = false
	clearPreview()
	if gui then gui:Destroy() gui = nil end
	rows = {}
	selectedRow = nil
end)

UserInputService.InputBegan:Connect(function(input, gpe)
	if gpe or not equipped then return end
	if input.KeyCode == Enum.KeyCode.Q then selectNext() end
	if input.KeyCode == Enum.KeyCode.E then selectPrev() end
	if input.KeyCode == Enum.KeyCode.Tab then togglePanel() end
	if input.KeyCode == Enum.KeyCode.R then rotateItem(90) end
	if input.KeyCode == Enum.KeyCode.T then flipItem() end
end)

UserInputService.InputChanged:Connect(function(input, gpe)
	if gpe or not equipped then return end
	if input.UserInputType == Enum.UserInputType.MouseWheel then
		if input.Position.Z > 0 then selectNext() elseif input.Position.Z < 0 then selectPrev() end
	end
end)

BlockListEvent.OnClientEvent:Connect(function(list)
	blocks = list
	selectedIndex = 1
	markPreviewDirty()
	print("HAMMER blocks=" .. #list)
	if equipped then rebuildList() end
end)

game:GetService("RunService").RenderStepped:Connect(function()
	if equipped and #blocks > 0 then
		if previewDirty then rebuildPreview() end
		positionPreview()
	end
end)]]

hammer.Server.Source = serverSrc
hammer.Client.Source = clientSrc
return "rewritten"
end)()
