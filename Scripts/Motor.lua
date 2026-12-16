---@class MotorClass : ShapeClass
MotorClass = class()
MotorClass.maxParentCount = -1
MotorClass.maxChildCount = -1
MotorClass.connectionInput = sm.interactable.connectionType.compositeIO
MotorClass.connectionOutput = sm.interactable.connectionType.bearing + sm.interactable.connectionType.piston
MotorClass.colorNormal = sm.color.new(0xaaaa00ff)
MotorClass.colorHighlight = sm.color.new(0xffff00ff)

-- TODO:    When SM 1.0.7 arives to public, merge the self.sv.springs into self.sv.bearings as they nolonger require
--          special handling.
-- NOTE:    SM 1.1.0.915 not fixed yet

local math_abs = math.abs
local math_max = math.max
local math_rad = math.rad
local math_deg = math.deg
local math_huge = math.huge
local math_pi = math.pi

local sm_util_clamp = sm.util.clamp

local DEG_TO_RAD = math_rad(1)
local RAD_TO_RPM = 30 / math_pi
local BEARING_POWER_COEFF = 30000 / math_pi
local PISTON_POWER_COEFF = BEARING_POWER_COEFF * 6
local EFFICIENCY = 1 / 0.85
local TWO_PI = math_pi * 2
local SPRING_ANGLE_GAIN = 5.0

local function wrapAngle(angle)
    return (angle + math_pi) % TWO_PI - math_pi
end

-- SERVER --

function MotorClass:sv_createData()
    return {
        ---Sets the bearing(s) speed
        ---@param speed number The speed to set to bearing(s)
        setBearingSpeed = function(speed)
            sm.scrapcomputers.errorHandler.assertArgument(speed, nil, {"number"})
            sm.scrapcomputers.errorHandler.assert(math_abs(speed) ~= math_huge, nil, "Cannot set a non-finite bearing speed!")

            self.sv.bearingSpeed = math_rad(speed)
            self.sv.updateBearings = true
        end,

        ---Sets the bearing(s) angle
        ---@param angle number The angle to set to bearing(s)
        setBearingAngle = function(angle)
            sm.scrapcomputers.errorHandler.assertArgument(angle, nil, {"number", "nil"})

            if angle then
                sm.scrapcomputers.errorHandler.assert(math_abs(angle) ~= math_huge, nil, "Cannot set a non-finite bearing angle!")
            end

            self.sv.targetAngle = angle and wrapAngle(math_rad(angle)) or nil
            self.sv.updateBearings = true
        end,

        ---Sets the bearing(s) torque
        ---@param torque number The torque to set to bearing(s)
        setTorque = function(torque)
            sm.scrapcomputers.errorHandler.assertArgument(torque, nil, {"number"})
            sm.scrapcomputers.errorHandler.assert(math_abs(torque) ~= math_huge, nil, "Cannot set a non-finite bearing torque!")
            sm.scrapcomputers.errorHandler.assert(torque >= 0, nil, "Torque cannot be negative!")

            self.sv.torque = torque
            self.sv.updateBearings = true
        end,

        ---Sets the piston(s) speed
        ---@param speed number The speed to set to piston(s)
        setPistonSpeed = function(speed)
            sm.scrapcomputers.errorHandler.assertArgument(speed, nil, {"number"})
            sm.scrapcomputers.errorHandler.assert(math_abs(speed) ~= math_huge, nil, "Cannot set a non-finite piston speed!")

            self.sv.pistonSpeed = math_abs(speed)
            self.sv.updatePistons = true
        end,

        ---Sets the piston(s) length
        ---@param length number The length to set to piston(s)
        setLength = function(length)
            sm.scrapcomputers.errorHandler.assertArgument(length, nil, {"number"})
            sm.scrapcomputers.errorHandler.assert(math_abs(length) ~= math_huge, nil, "Cannot set a non-finite piston length!")
            sm.scrapcomputers.errorHandler.assert(length >= 0, nil, "Piston length cannot be negative!")

            self.sv.length = length
            self.sv.updatePistons = true
        end,

        ---Sets the piston(s) force
        ---@param force number The force to set to
        setForce = function(force)
            sm.scrapcomputers.errorHandler.assertArgument(force, nil, {"number"})
            sm.scrapcomputers.errorHandler.assert(math_abs(force) ~= math_huge, nil, "Cannot set a non-finite piston force!")

            self.sv.force = math_abs(force)
            self.sv.updatePistons = true
        end,
        
        ---Gets the bearing's current angle. Note that only 1 bearing can be connected!
        ---@return number angle The current angle
        getCurrentAngle = function ()
            sm.scrapcomputers.errorHandler.assert(self.sv.bearingCount == 1, nil, "Only 1 bearing can be connected!")

            local joint = self.sv.bearings[1] or self.sv.springs[1]
            return math_deg(joint:getAngle())
        end,

        ---Gets the pistons's current length. Note that only 1 piston can be connected!
        ---@return number length The current length
        getCurrentLength = function ()
            sm.scrapcomputers.errorHandler.assert(self.sv.pistonCount == 1, nil, "Only 1 piston can be connected!")

            return self.sv.pistons[1]:getLength()
        end
    }
end

function MotorClass:server_onCreate()
    self.sv = {
        bearings = {},
        springs = {},
        pistons = {},

        bearingsReversed = {},
        jointBearingEnabled = {},

        bearingSpeed = 0,
        torque = 1000,
        targetAngle = nil,
        
        pistonSpeed = 0,
        force = 1000,
        length = 0,

        updateBearings = true,
        updatePistons = true,
        wasPowered = true,
        
        jointCount = 0,
        bearingCount = 0,
        pistonCount = 0,
        lastPower = nil,
    }

    self:sv_cacheJoints()
end

function MotorClass:server_onFixedUpdate()
    local sv = self.sv
    local joints = self.interactable:getJoints()

    if #joints ~= sv.jointCount then
        self:sv_cacheJoints(joints)
    else
        local bearingsReversed = sv.bearingsReversed
        local jointBearingEnabled = sv.jointBearingEnabled
        local needsRecache = false

        for _, joint in ipairs(joints) do
            local id = joint.id
            local prevEnabled = jointBearingEnabled[id]

            if prevEnabled == nil or joint:getBearingEnabled() ~= prevEnabled then
                needsRecache = true
                break
            end

            local prevReversed = bearingsReversed[id]

            if prevReversed ~= nil then
                local isReversed = joint:isReversed()
                if prevReversed ~= isReversed then
                    bearingsReversed[id] = isReversed
                    sv.updateBearings = true
                end
            end
        end

        if needsRecache then
            self:sv_cacheJoints(joints)
        end
    end

    local hasPower = false
    for _, parent in ipairs(self.interactable:getParents()) do
        if parent.active then
            hasPower = true
            break
        end
    end

    if not hasPower and sv.wasPowered then
        self:sv_onPowerLoss()
    elseif hasPower and not sv.wasPowered then
        sv.wasPowered = true
        sv.updateBearings = true
        sv.updatePistons = true
    end

    if hasPower then
        local bearingSpeed = sv.bearingSpeed
        local torque = sv.torque
        local targetAngle = sv.targetAngle
        local updateBearings = sv.updateBearings
        local springs = sv.springs

        if updateBearings then
            if not targetAngle then
                for _, bearing in ipairs(sv.bearings) do
                    bearing:setMotorVelocity(bearingSpeed, torque)
                end
            else
                for _, bearing in ipairs(sv.bearings) do
                    bearing:setTargetAngle(targetAngle, bearingSpeed, torque)
                end
            end

            sv.updateBearings = false
        end

        if not targetAngle then
            if updateBearings then
                for _, spring in ipairs(springs) do
                    spring:setMotorVelocity(bearingSpeed, torque)
                end
            end
        elseif #springs > 0 then
            local absSpeed = math_abs(bearingSpeed)
            local bearingsReversed = sv.bearingsReversed

            for _, spring in ipairs(springs) do
                local currentAngle = spring:getAngle()

                if not bearingsReversed[spring.id] then
                    currentAngle = -currentAngle
                end

                local error = wrapAngle(targetAngle - currentAngle)
                local calculatedSpeed = sm_util_clamp(error * SPRING_ANGLE_GAIN, -absSpeed, absSpeed)
                spring:setMotorVelocity(calculatedSpeed, torque)
            end
        end

        if sv.updatePistons then
            for _, piston in ipairs(sv.pistons) do
                piston:setTargetLength(sv.length, sv.pistonSpeed, sv.force)
            end

            sv.updatePistons = false
        end
    end

    local totalPower = 0

    local torque = sv.torque
    if torque > 0 then
        local absSpeed = math_abs(sv.bearingSpeed)
        local powerSpeed = math_max(absSpeed, DEG_TO_RAD)
        local bearingRpm = powerSpeed * RAD_TO_RPM
        local bearingPower = (bearingRpm * torque / BEARING_POWER_COEFF) * EFFICIENCY

        totalPower = totalPower + (bearingPower * sv.bearingCount)
    end

    local force = sv.force
    if force > 0 then
        local pistonPowerSpeed = math_max(sv.pistonSpeed, 1)
        local pistonPower = (pistonPowerSpeed * force / PISTON_POWER_COEFF) * EFFICIENCY

        totalPower = totalPower + (pistonPower * sv.pistonCount)
    end

    if totalPower ~= sv.lastPower then
        sv.lastPower = totalPower
        sm.scrapcomputers.powerManager.updatePowerInstance(self.shape.id, totalPower)
    end
end

function MotorClass:sv_cacheJoints(joints)
    joints = joints or self.interactable:getJoints()

    local sv = self.sv
    sv.bearings, sv.springs, sv.pistons = {}, {}, {}
    sv.bearingsReversed = {}
    sv.jointBearingEnabled = {}
    sv.bearingCount = 0
    sv.pistonCount = 0

    for _, joint in ipairs(joints) do
        local bearingEnabled = joint:getBearingEnabled()
        sv.jointBearingEnabled[joint.id] = bearingEnabled

        if bearingEnabled then
            sv.bearingsReversed[joint.id] = joint:isReversed()
            sv.bearingCount = sv.bearingCount + 1

            if joint.type == "bearing" then
                table.insert(sv.bearings, joint)
            else
                table.insert(sv.springs, joint)
            end
        else
            table.insert(sv.pistons, joint)
            sv.pistonCount = sv.pistonCount + 1
        end
    end

    sv.jointCount = #joints
    sv.updateBearings = true
    sv.updatePistons = true
end

function MotorClass:sv_onPowerLoss()
    self.sv.wasPowered = false

    for _, bearing in ipairs(self.sv.bearings) do bearing:setMotorVelocity(0, 0) end
    for _, spring in ipairs(self.sv.springs) do spring:setMotorVelocity(0, 0) end
    for _, piston in ipairs(self.sv.pistons) do piston:setTargetLength(0, 0, 0) end
end

sm.scrapcomputers.componentManager.toComponent(MotorClass, "Motors", true, nil, true)