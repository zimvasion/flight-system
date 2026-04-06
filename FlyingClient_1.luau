local Players = game:GetService("Players")
local UIS = game:GetService("UserInputService")
local RunService = game:GetService("RunService")
local TweenService = game:GetService("TweenService")
local RS = game:GetService("ReplicatedStorage")
local Lighting = game:GetService("Lighting")

local player = Players.LocalPlayer
local camera = workspace.CurrentCamera
local playerGui = player:WaitForChild("PlayerGui")

local FlyingRemotes = RS:WaitForChild("FlyingRemotes")
local SonicBoomEvent = FlyingRemotes:WaitForChild("SonicBoom")
local GroundSlamEvent = FlyingRemotes:WaitForChild("GroundSlam")
local FlyAnimModule = require(RS:WaitForChild("FlyAnimModule"))
local RockModule = require(RS:WaitForChild("RockModule"))

-- === TUNING ===
local LIFTOFF_HEIGHT = 8     -- how high the initial hover goes
local LIFTOFF_TIME = 0.8     -- seconds before free flight kicks in
local MAX_NORMAL_SPEED = 150  -- top speed without sonic boom
local SONIC_BOOM_SPEED = 400  -- speed during sonic boom
local SONIC_BOOM_DURATION = 5
local SONIC_BOOM_MIN_MPH = 100 -- gotta be going this fast to activate it
local STUDS_TO_MPH = 1.36
local ACCEL_RATE = 130
local STOP_DRAG = 0.65       -- how fast you slow down when not pressing anything

local BASE_FOV = 70
local FLYING_IDLE_FOV = 70
local FLYING_MOVE_FOV_MAX = 88
local SONIC_BOOM_FOV = 110
local CAMERA_TILT_INTENSITY = 3

-- === STATE ===
local isFlying = false
local isSonicBoom = false
local isLiftingOff = false
local currentSpeed = 0
local currentFOV = BASE_FOV
local targetFOV = BASE_FOV
local sonicBoomTimer = 0
local shakeTimeLeft = 0
local shakeIntensity = 0
local destructionClock = 0
local speedLineClock = 0

local reentryActive = false
local meteorFirePart = nil
local meteorWeld = nil
local meteorFadeTarget = 0
local meteorFadeCurrent = 0
local cameraTilt = 0
local hoverTime = 0
local flightDirection = Vector3.new(0, 0, -1)
local flyVelocity = nil
local flyOrientation = nil
local flyAttachment = nil
local activeTrails = {}
local windAttachment = nil
local windEmitter = nil

-- post-processing instances that get tweened during flight
-- these sit in Lighting and adjust contrast/blur/DOF based on speed
local flyCC = Instance.new("ColorCorrectionEffect")
flyCC.Name = "FlyCC"
flyCC.Brightness = 0
flyCC.Contrast = 0
flyCC.Saturation = 0
flyCC.Parent = Lighting

local flyBlur = Instance.new("BlurEffect")
flyBlur.Name = "FlyBlur"
flyBlur.Size = 0
flyBlur.Parent = Lighting

local flyDOF = Instance.new("DepthOfFieldEffect")
flyDOF.Name = "FlyDOF"
flyDOF.FarIntensity = 0
flyDOF.FocusDistance = 50
flyDOF.InFocusRadius = 200
flyDOF.NearIntensity = 0
flyDOF.Parent = Lighting

local speedHUD = Instance.new("ScreenGui")
speedHUD.Name = "SpeedHUD"
speedHUD.Enabled = false
speedHUD.Parent = playerGui

local function smoothDamp(a, b, dt, t)
	return a + (b - a) * math.clamp(dt / math.max(t, 0.001), 0, 1)
end

local function getHRP()
	local c = player.Character
	return c and c:FindFirstChild("HumanoidRootPart")
end

local function getHumanoid()
	local c = player.Character
	return c and c:FindFirstChildOfClass("Humanoid")
end

-- === TRAILS ===
local function createTrail(part, c1, c2)
	local a0 = Instance.new("Attachment")
	a0.Position = Vector3.new(0, 0, 0.3)
	a0.Parent = part
	local a1 = Instance.new("Attachment")
	a1.Position = Vector3.new(0, 0, -0.3)
	a1.Parent = part
	local trail = Instance.new("Trail")
	trail.Attachment0 = a0
	trail.Attachment1 = a1
	trail.Lifetime = 0.4
	trail.MinLength = 0.05
	trail.FaceCamera = true
	trail.LightEmission = 0.8
	trail.LightInfluence = 0.2
	trail.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.3),
		NumberSequenceKeypoint.new(0.5, 0.6),
		NumberSequenceKeypoint.new(1, 1),
	})
	trail.WidthScale = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 1),
		NumberSequenceKeypoint.new(1, 0.2),
	})
	trail.Color = ColorSequence.new(c1, c2)
	trail.Enabled = false
	trail.Parent = part
	return {trail = trail, a0 = a0, a1 = a1}
end

local function setupTrails(char)
	for _, t in activeTrails do
		if t.trail then t.trail:Destroy() end
		if t.a0 then t.a0:Destroy() end
		if t.a1 then t.a1:Destroy() end
	end
	activeTrails = {}

	-- blue/white trails on all 4 limbs
	for _, info in {
		{name = "Right Arm", c1 = Color3.fromRGB(180, 220, 255), c2 = Color3.fromRGB(100, 150, 255)},
		{name = "Left Arm", c1 = Color3.fromRGB(180, 220, 255), c2 = Color3.fromRGB(100, 150, 255)},
		{name = "Right Leg", c1 = Color3.fromRGB(200, 200, 255), c2 = Color3.fromRGB(130, 140, 220)},
		{name = "Left Leg", c1 = Color3.fromRGB(200, 200, 255), c2 = Color3.fromRGB(130, 140, 220)},
	} do
		local part = char:FindFirstChild(info.name)
		if part then table.insert(activeTrails, createTrail(part, info.c1, info.c2)) end
	end
end

local function setTrailsEnabled(on, intensity)
	for _, t in activeTrails do
		t.trail.Enabled = on
		if on then t.trail.Lifetime = math.clamp(0.15 + intensity * 0.5, 0.15, 0.6) end
	end
end

-- === WIND ===
local function setupWind(char)
	local hrp = char:FindFirstChild("HumanoidRootPart")
	if not hrp then return end
	if windAttachment then windAttachment:Destroy() end
	windAttachment = Instance.new("Attachment")
	windAttachment.Parent = hrp
	windEmitter = Instance.new("ParticleEmitter")
	windEmitter.Rate = 0
	windEmitter.Lifetime = NumberRange.new(0.2, 0.5)
	windEmitter.Speed = NumberRange.new(40, 80)
	windEmitter.SpreadAngle = Vector2.new(15, 15)
	windEmitter.Size = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.08),
		NumberSequenceKeypoint.new(1, 0.02),
	})
	windEmitter.Transparency = NumberSequence.new({
		NumberSequenceKeypoint.new(0, 0.5),
		NumberSequenceKeypoint.new(1, 1),
	})
	windEmitter.Color = ColorSequence.new(Color3.fromRGB(220, 235, 255))
	windEmitter.LightEmission = 0.6
	windEmitter.EmissionDirection = Enum.NormalId.Back
	windEmitter.Enabled = false
	windEmitter.Parent = windAttachment
end

-- === SPEED LINES ===
local function spawnSpeedLines(hrp, count, intensity)
	for i = 1, count do
		local l = Instance.new("Part")
		local len = math.random(6, 18) * intensity
		l.Size = Vector3.new(0.1, 0.1, len)
		l.CFrame = hrp.CFrame * CFrame.new((math.random() - 0.5) * 14, (math.random() - 0.5) * 14, math.random(3, 12))
		l.Anchored = true
		l.CanCollide = false
		l.Material = Enum.Material.Neon
		l.Transparency = math.random(5, 8) / 10
		l.Color = Color3.fromRGB(210, 225, 245)
		l.Parent = workspace
		TweenService:Create(l, TweenInfo.new(0.25, Enum.EasingStyle.Linear), {
			CFrame = l.CFrame * CFrame.new(0, 0, -math.random(40, 80)),
			Transparency = 1,
		}):Play()
		task.delay(0.3, function() l:Destroy() end)
	end
end

-- === SONIC BOOM VFX ===
local function createSonicBoomVFX(hrp)
	for i = 1, 25 do
		local l = Instance.new("Part")
		local len = math.random(12, 35)
		l.Size = Vector3.new(0.15, 0.15, len)
		l.CFrame = hrp.CFrame * CFrame.new((math.random() - 0.5) * 16, (math.random() - 0.5) * 16, math.random(5, 20))
		l.Anchored = true
		l.CanCollide = false
		l.Material = Enum.Material.Neon
		l.Transparency = math.random(2, 5) / 10
		l.Color = math.random() > 0.4 and Color3.fromRGB(220, 235, 255) or Color3.fromRGB(170, 200, 255)
		l.Parent = workspace
		TweenService:Create(l, TweenInfo.new(math.random(3, 6) / 10, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {
			CFrame = l.CFrame * CFrame.new(0, 0, -math.random(60, 120)),
			Transparency = 1,
			Size = Vector3.new(0.05, 0.05, len * 1.5),
		}):Play()
		task.delay(0.7, function() l:Destroy() end)
	end
	flyBlur.Size = 15
	TweenService:Create(flyBlur, TweenInfo.new(0.5, Enum.EasingStyle.Quad, Enum.EasingDirection.Out), {Size = 0}):Play()
end

-- === SHIFT LOCK ===
local shiftLockOffset = Vector3.new(1.75, 0, 0)
local currentCamOffset = Vector3.zero

local function isShiftLocked()
	local ok, v = pcall(function() return UIS.MouseBehavior == Enum.MouseBehavior.LockCenter end)
	return ok and v
end

local function updateShiftLock(dt)
	local h = player.Character and player.Character:FindFirstChildOfClass("Humanoid")
	if not h then return end
	local tgt = isShiftLocked() and shiftLockOffset or Vector3.zero
	currentCamOffset = currentCamOffset:Lerp(tgt, math.clamp(dt * 8, 0, 1))
	h.CameraOffset = currentCamOffset
end

-- sets up LinearVelocity + AlignOrientation on the HRP
-- both need a shared attachment to act through
local function createFlightConstraints(hrp)
	flyAttachment = Instance.new("Attachment")
	flyAttachment.Parent = hrp

	-- VectorVelocity mode = direct world-space velocity, no relative transforms
	flyVelocity = Instance.new("LinearVelocity")
	flyVelocity.Attachment0 = flyAttachment
	flyVelocity.MaxForce = math.huge
	flyVelocity.RelativeTo = Enum.ActuatorRelativeTo.World
	flyVelocity.VectorVelocity = Vector3.new(0, LIFTOFF_HEIGHT / LIFTOFF_TIME * 2, 0)
	flyVelocity.Parent = hrp

	-- OneAttachment mode = targets a world CFrame directly
	flyOrientation = Instance.new("AlignOrientation")
	flyOrientation.Attachment0 = flyAttachment
	flyOrientation.Mode = Enum.OrientationAlignmentMode.OneAttachment
	flyOrientation.MaxTorque = math.huge
	flyOrientation.Responsiveness = 40
	flyOrientation.CFrame = hrp.CFrame
	flyOrientation.Parent = hrp
end

-- === FLIGHT ===
-- PlatformStand stops the default movement from fighting our velocity
local function startFlight()
	local hrp = getHRP()
	local hum = getHumanoid()
	if not hrp or not hum or isFlying or isLiftingOff then return end
	isLiftingOff = true
	hum.PlatformStand = true
	flightDirection = camera.CFrame.LookVector

	FlyAnimModule:Init(player.Character)
	FlyAnimModule:Start()
	FlyAnimModule:SetState("idle")

	createFlightConstraints(hrp)

	task.delay(LIFTOFF_TIME, function()
		isLiftingOff = false
		isFlying = true
		currentSpeed = 0
		if flyVelocity then flyVelocity.VectorVelocity = Vector3.zero end
	end)
end

local function endSonicBoom()
	if not isSonicBoom then return end
	isSonicBoom = false
	sonicBoomTimer = 0
end

local function stopFlight()
	if not isFlying and not isLiftingOff then return end
	isFlying = false
	endSonicBoom()
	isLiftingOff = false
	currentSpeed = 0
	targetFOV = BASE_FOV
	hoverTime = 0
	local hum = getHumanoid()
	if hum then hum.PlatformStand = false end
	if flyVelocity then flyVelocity:Destroy(); flyVelocity = nil end
	if flyOrientation then flyOrientation:Destroy(); flyOrientation = nil end
	if flyAttachment then flyAttachment:Destroy(); flyAttachment = nil end
	setTrailsEnabled(false, 0)
	if windEmitter then windEmitter.Enabled = false end

	meteorFadeTarget = 0
	meteorFadeCurrent = 0
	reentryActive = false
	if meteorFirePart then
		for _, d in meteorFirePart:GetDescendants() do
			if d:IsA("Beam") then
				d.Enabled = false
				d.Transparency = NumberSequence.new(1)
			end
		end
	end

	-- blend anim back to rest then shut it down
	FlyAnimModule:SetState("none")
	task.delay(0.3, function() FlyAnimModule:Stop() end)
end

local function activateSonicBoom()
	if not isFlying or isSonicBoom then return end
	if currentSpeed * STUDS_TO_MPH < SONIC_BOOM_MIN_MPH then return end
	local hrp = getHRP()
	if not hrp then return end
	isSonicBoom = true
	sonicBoomTimer = SONIC_BOOM_DURATION
	currentSpeed = SONIC_BOOM_SPEED
	shakeTimeLeft = 0.5
	shakeIntensity = 4
	createSonicBoomVFX(hrp)
	SonicBoomEvent:FireServer(hrp.Position, 45)
end

UIS.InputBegan:Connect(function(input, gp)
	if gp then return end
	if input.KeyCode == Enum.KeyCode.F then
		if isFlying then stopFlight() else startFlight() end
	elseif input.KeyCode == Enum.KeyCode.E then
		activateSonicBoom()
	end
end)

-- === PRE-CLEAR ===
-- turns off collision on parts ahead of us and tells the server to destroy them
local function preClearPath(hrp, dir, speed)
	local ahead = hrp.Position + dir * math.clamp(speed * 0.2, 5, 30)
	local radius = isSonicBoom and 22 or 10
	local op = OverlapParams.new()
	op.FilterType = Enum.RaycastFilterType.Include
	local hq = workspace:FindFirstChild("RobloxHQ")
	if not hq then return end
	op.FilterDescendantsInstances = {hq}
	for _, p in workspace:GetPartBoundsInRadius(ahead, radius, op) do
		if p:IsA("BasePart") then p.CanCollide = false end
	end
	for _, p in workspace:GetPartBoundsInRadius(hrp.Position, 6, op) do
		if p:IsA("BasePart") then p.CanCollide = false end
	end
	SonicBoomEvent:FireServer(ahead, radius)
end

-- === RE-ENTRY FIRE ===
local function setupReentry(character)
	local hrp = character:FindFirstChild("HumanoidRootPart")
	if not hrp then return end

	if meteorFirePart and meteorFirePart.Parent then meteorFirePart:Destroy() end
	meteorFirePart = nil
	meteorFadeCurrent = 0
	meteorFadeTarget = 0

	local template = RS:FindFirstChild("MeteorFire")
	if not template then return end

	meteorFirePart = template:Clone()
	meteorFirePart.Name = "MeteorEffect"
	meteorFirePart.Massless = true
	meteorFirePart.CanCollide = false
	meteorFirePart.Parent = character

	-- weld offset puts the fire in front, rotated to face forward
	meteorWeld = Instance.new("Weld")
	meteorWeld.Part0 = hrp
	meteorWeld.Part1 = meteorFirePart
	meteorWeld.C0 = CFrame.new(0, -0.5, -2.8) * CFrame.Angles(math.rad(90), 0, 0)
	meteorWeld.Parent = hrp

	for _, d in meteorFirePart:GetDescendants() do
		if d:IsA("Beam") then
			d.Enabled = false
			d:SetAttribute("_origTransSeq", true)
		end
	end
end

local function updateReentry(speed, goingDown, dt)
	if not meteorFirePart then return end

	local shouldBeActive = (goingDown and speed > 120) or (speed > 250 and flightDirection.Y < -0.3)

	if shouldBeActive then
		meteorFadeTarget = math.clamp((speed - 150) / 200, 0, 1)
	else
		meteorFadeTarget = 0
	end

	local fadeSpeed = meteorFadeTarget > meteorFadeCurrent and 6 or 4
	meteorFadeCurrent = meteorFadeCurrent + (meteorFadeTarget - meteorFadeCurrent) * math.clamp(fadeSpeed * dt, 0, 1)

	if meteorFadeCurrent > 0.01 then
		for _, d in meteorFirePart:GetDescendants() do
			if d:IsA("Beam") then
				if not d.Enabled then d.Enabled = true end
				local fadeAlpha = 1 - meteorFadeCurrent
				d.Transparency = NumberSequence.new({
					NumberSequenceKeypoint.new(0, math.clamp(fadeAlpha, 0, 0.95)),
					NumberSequenceKeypoint.new(1, 1),
				})
			end
		end
		reentryActive = true
	elseif reentryActive then
		for _, d in meteorFirePart:GetDescendants() do
			if d:IsA("Beam") then d.Enabled = false end
		end
		reentryActive = false
		meteorFadeCurrent = 0
	end
end

-- checks if we're about to hit the ground while diving and triggers a slam
local function isPartInBuilding(part)
	local parent = part.Parent
	while parent and parent ~= workspace do
		if parent.Name == "RobloxHQ" then return true end
		parent = parent.Parent
	end
	return false
end

local function checkGroundSlam(hrp)
	if not isFlying or currentSpeed <= 80 then return end
	if hrp.Position.Y >= 100 then return end
	if hrp:GetAttribute("SpaceReturning") then return end

	local velDir = hrp.AssemblyLinearVelocity
	if velDir.Y >= -30 then return end

	local rayParams = RaycastParams.new()
	rayParams.FilterType = Enum.RaycastFilterType.Exclude
	local char = player.Character
	if char then rayParams.FilterDescendantsInstances = {char} end

	local result = workspace:Raycast(hrp.Position, velDir.Unit * 2, rayParams)
	if not result or not result.Instance then return end

	-- only slam on actual ground, not building parts or space objects
	if isPartInBuilding(result.Instance) then return end
	if result.Instance.Name == "Earth" or result.Instance.Name == "Sun" then return end

	GroundSlamEvent:FireServer(result.Position, velDir.Magnitude)
	shakeTimeLeft = 0.8
	shakeIntensity = math.clamp(velDir.Magnitude / 50, 3, 8)
	stopFlight()
	hrp.AssemblyLinearVelocity = Vector3.zero
	hrp.AssemblyAngularVelocity = Vector3.zero
end

-- === MAIN LOOP ===
RunService.RenderStepped:Connect(function(dt)
	local hrp = getHRP()
	if not hrp then return end
	updateShiftLock(dt)

	if isFlying and flyVelocity and flyOrientation then
		local camCF = camera.CFrame
		local camLook, camRight = camCF.LookVector, camCF.RightVector

		-- input direction from WASD + vertical from space/ctrl
		local moveDir = Vector3.zero
		local hasHorizontal = false
		if UIS:IsKeyDown(Enum.KeyCode.W) then moveDir = moveDir + camLook; hasHorizontal = true end
		if UIS:IsKeyDown(Enum.KeyCode.S) then moveDir = moveDir - camLook; hasHorizontal = true end
		if UIS:IsKeyDown(Enum.KeyCode.A) then moveDir = moveDir - camRight; hasHorizontal = true end
		if UIS:IsKeyDown(Enum.KeyCode.D) then moveDir = moveDir + camRight; hasHorizontal = true end
		if UIS:IsKeyDown(Enum.KeyCode.Space) then moveDir = moveDir + Vector3.yAxis * 0.5 end
		if UIS:IsKeyDown(Enum.KeyCode.LeftControl) then moveDir = moveDir - Vector3.yAxis * 0.5 end

		local hasInput = moveDir.Magnitude > 0.1
		local verticalOnly = hasInput and not hasHorizontal
		local desiredDir = hasInput and moveDir.Unit or nil

		if isSonicBoom then
			sonicBoomTimer = sonicBoomTimer - dt
			-- if timer runs out but youre still diving, keep the speed going
			-- otherwise end the boost
			if sonicBoomTimer <= 0 then
				if flightDirection.Y >= -0.3 then
					endSonicBoom()
				end
			end
		end

		local velY = hrp.AssemblyLinearVelocity.Y
		local isDiving = velY < -50
		updateReentry(currentSpeed, isDiving, dt)

		-- acceleration eases off as you approach max speed
		-- the headroom formula makes it ramp up fast at low speed and taper off near the cap
		local maxSpeed = isSonicBoom and SONIC_BOOM_SPEED or MAX_NORMAL_SPEED
		if hasHorizontal then
			local headroom = 1 - (currentSpeed / maxSpeed)
			currentSpeed = math.min(currentSpeed + ACCEL_RATE * (0.3 + 0.7 * math.max(headroom, 0)) * dt, maxSpeed)
		elseif not isSonicBoom then
			-- exponential drag when no keys pressed, drops off fast then slows down
			currentSpeed = currentSpeed * (STOP_DRAG ^ (dt * 60))
			if currentSpeed < 2 then currentSpeed = 0 end
		end

		-- lerp toward camera look, high alpha = responsive turning
		if hasInput and desiredDir and hasHorizontal then
			local t = math.clamp(dt * 20, 0, 0.9)
			flightDirection = flightDirection:Lerp(desiredDir, t)
			if flightDirection.Magnitude > 0.001 then flightDirection = flightDirection.Unit end
		end

		local targetVel
		if verticalOnly then
			targetVel = moveDir.Unit * 30
		else
			targetVel = flightDirection * currentSpeed
		end
		flyVelocity.VectorVelocity = flyVelocity.VectorVelocity:Lerp(targetVel, math.clamp(dt * 20, 0, 1))

		-- pitch + bank angle from cross product so turns tilt the body
		if currentSpeed > 2 then
			local flyDir = flightDirection
			local flatDir = Vector3.new(flyDir.X, 0, flyDir.Z)
			if flatDir.Magnitude > 0.01 then
				flatDir = flatDir.Unit
				local pitch = math.asin(math.clamp(flyDir.Y, -0.85, 0.85))
				local bankAngle = 0
				if hasInput and desiredDir then
					bankAngle = math.clamp(-flightDirection:Cross(desiredDir).Y * 2.5, -0.6, 0.6)
				end
				local targetCF = CFrame.lookAt(Vector3.zero, flatDir) * CFrame.Angles(pitch, 0, bankAngle)
				flyOrientation.CFrame = flyOrientation.CFrame:Lerp(CFrame.new(hrp.Position) * targetCF, math.clamp(dt * 12, 0, 1))
			end
		else
			-- idle hover bob
			hoverTime = hoverTime + dt
			flyVelocity.VectorVelocity = Vector3.new(0, math.sin(hoverTime * 2) * 0.3, 0)
			local uprightCF = CFrame.lookAt(hrp.Position, hrp.Position + Vector3.new(camera.CFrame.LookVector.X, 0, camera.CFrame.LookVector.Z))
			flyOrientation.CFrame = flyOrientation.CFrame:Lerp(uprightCF, math.clamp(dt * 5, 0, 1))
		end

		local speedRatio = math.clamp(currentSpeed / MAX_NORMAL_SPEED, 0, 1)
		if isSonicBoom then
			targetFOV = SONIC_BOOM_FOV
		elseif currentSpeed > 5 then
			targetFOV = FLYING_IDLE_FOV + (FLYING_MOVE_FOV_MAX - FLYING_IDLE_FOV) * speedRatio
		else
			targetFOV = FLYING_IDLE_FOV
		end

		if isSonicBoom then
			FlyAnimModule:SetState("sonicboom")
		elseif hasHorizontal and currentSpeed > 5 then
			FlyAnimModule:SetState("flying")
		else
			FlyAnimModule:SetState("idle")
		end

		-- pre-clear buildings ahead, faster interval during sonic boom
		if currentSpeed > 60 and hrp.Position.Y < 200 and not hrp:GetAttribute("SpaceReturning") then
			destructionClock = destructionClock + dt
			local interval = isSonicBoom and 0.06 or 0.12
			if destructionClock >= interval then
				destructionClock = 0
				preClearPath(hrp, flightDirection, currentSpeed)
			end
		end

		if currentSpeed > 20 then
			setTrailsEnabled(true, isSonicBoom and 1 or speedRatio)
		else
			setTrailsEnabled(false, 0)
		end

		if windEmitter then
			if currentSpeed > 40 then
				windEmitter.Enabled = true
				windEmitter.Rate = isSonicBoom and 120 or math.clamp(speedRatio * 60, 5, 60)
				windEmitter.Speed = NumberRange.new(currentSpeed * 0.5, currentSpeed * 0.8)
			else
				windEmitter.Enabled = false
			end
		end

		if currentSpeed > 80 then
			speedLineClock = speedLineClock + dt
			local int2 = isSonicBoom and 0.08 or 0.2
			if speedLineClock >= int2 then
				speedLineClock = 0
				spawnSpeedLines(hrp, isSonicBoom and 5 or 2, isSonicBoom and 1.5 or speedRatio)
			end
		end

		-- camera roll from dot product of right vector vs velocity
		if currentSpeed > 5 and flyVelocity.VectorVelocity.Magnitude > 5 then
			cameraTilt = smoothDamp(cameraTilt, -camRight:Dot(flyVelocity.VectorVelocity.Unit) * CAMERA_TILT_INTENSITY, dt, 0.2)
		else
			cameraTilt = smoothDamp(cameraTilt, 0, dt, 0.2)
		end

		flyCC.Contrast = smoothDamp(flyCC.Contrast, isSonicBoom and 0.2 or speedRatio * 0.1, dt, 0.2)
		flyCC.Saturation = smoothDamp(flyCC.Saturation, isSonicBoom and 0.25 or speedRatio * 0.1, dt, 0.2)

		if reentryActive and meteorFadeCurrent > 0.1 then
			flyCC.TintColor = flyCC.TintColor:Lerp(Color3.fromRGB(255, 230, 200), dt * 4)
			flyCC.Contrast = smoothDamp(flyCC.Contrast, 0.15 + meteorFadeCurrent * 0.1, dt, 0.15)
			flyCC.Brightness = smoothDamp(flyCC.Brightness, meteorFadeCurrent * 0.05, dt, 0.15)
		else
			flyCC.TintColor = flyCC.TintColor:Lerp(isSonicBoom and Color3.fromRGB(220, 230, 255) or Color3.fromRGB(255, 255, 255), dt * 3)
		end
		flyDOF.FarIntensity = smoothDamp(flyDOF.FarIntensity, isSonicBoom and 0.15 or 0, dt, 0.3)
	else
		targetFOV = BASE_FOV
		cameraTilt = smoothDamp(cameraTilt, 0, dt, 0.12)
		setTrailsEnabled(false, 0)
		if windEmitter then windEmitter.Enabled = false end
		flyCC.Contrast = smoothDamp(flyCC.Contrast, 0, dt, 0.2)
		flyCC.Saturation = smoothDamp(flyCC.Saturation, 0, dt, 0.2)
		flyCC.TintColor = flyCC.TintColor:Lerp(Color3.fromRGB(255, 255, 255), dt * 3)
		flyDOF.FarIntensity = smoothDamp(flyDOF.FarIntensity, 0, dt, 0.3)
	end

	currentFOV = smoothDamp(currentFOV, targetFOV, dt, 0.18)
	camera.FieldOfView = currentFOV

	-- shake falloff
	if shakeTimeLeft > 0 then
		shakeTimeLeft = shakeTimeLeft - dt
		local s = shakeIntensity * (shakeTimeLeft / 0.5) ^ 2
		camera.CFrame = camera.CFrame * CFrame.new((math.random() - 0.5) * s, (math.random() - 0.5) * s, 0)
	end

	-- === GROUND SLAM ===
	-- short raycast to detect ground impact while diving
	checkGroundSlam(hrp)

	if math.abs(cameraTilt) > 0.01 then
		camera.CFrame = camera.CFrame * CFrame.Angles(0, 0, math.rad(cameraTilt))
	end
end)

-- === CRATER VFX ===
-- all clients render their own crater rocks based on impact speed
GroundSlamEvent.OnClientEvent:Connect(function(position, speed)
	local intensity = math.clamp((speed - 80) / 300, 0.3, 1)
	local craterCF = CFrame.new(position + Vector3.new(0, 5, 0))

	local debrisCount = math.floor(15 + intensity * 25)
	RockModule.Explosion(craterCF, debrisCount, 0.8, 2.5 + intensity * 2, false)

	-- staggered rock rings expanding outward
	local totalRows = math.floor(4 + intensity * 5)
	local startRadius = 7
	local radiusStep = 6 + intensity * 3

	for row = 1, totalRows do
		task.delay((row - 1) * 0.07, function()
			local radius = startRadius + (row - 1) * radiusStep
			local rocksThisRow = math.floor(6 + row * 2 + intensity * 3)
			local maxThisRow = rocksThisRow + 3
			local rowCF = CFrame.new(position + Vector3.new(0, 5, 0))
			RockModule.Crater(rowCF, radius, rocksThisRow, maxThisRow, false)
		end)
	end

	task.delay(0.15, function()
		RockModule.Explosion(craterCF, math.floor(8 + intensity * 12), 0.3, 1.5, false)
	end)
end)

-- === CHARACTER SETUP ===
local function onChar(char)
	isFlying = false
	isSonicBoom = false
	isLiftingOff = false
	currentSpeed = 0
	targetFOV = BASE_FOV
	currentFOV = BASE_FOV
	cameraTilt = 0
	sonicBoomTimer = 0
	shakeTimeLeft = 0
	hoverTime = 0
	flyVelocity = nil
	flyOrientation = nil
	currentCamOffset = Vector3.zero
	flightDirection = Vector3.new(0, 0, -1)
	task.wait(0.5)
	setupTrails(char)
	setupWind(char)
	setupReentry(char)

	pcall(function()
		for _, part in char:GetChildren() do
			if part:IsA("BasePart") then
				part.CollisionGroup = "Players"
			end
		end
	end)
end

player.CharacterAdded:Connect(onChar)
if player.Character then task.spawn(onChar, player.Character) end
