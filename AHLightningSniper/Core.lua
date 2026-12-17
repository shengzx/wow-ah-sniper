local ADDON = CreateFrame(string.char(70,114,97,109,101))
local PREFIX = string.char(124,99,102,102,51,51,99,99,102,102,91,233,169,172,229,176,143,230,133,167,230,139,141,229,141,150,231,139,153,229,135,187,93,124,114,32)
-- 新版使用账号级 SavedVariables；首次升级时从旧角色级变量迁移数据。
AHLightningSniperAccountDB = AHLightningSniperAccountDB or AHLightningSniperDB or {}
local DB = AHLightningSniperAccountDB
-- 暴力模式默认关闭；用户主动开启后按账号级设置保存。
if DB.bruteMode == nil then DB.bruteMode=false end
DB.bruteModeTestBuild=nil

-- 运行期间若其他插件副本/旧加载实例替换了全局 SavedVariables，
-- 每次授权判断和保存前都重新绑定到当前账号级数据库，避免继续读取旧表。
local function SyncAccountDB()
  if type(AHLightningSniperAccountDB) == string.char(116,97,98,108,101) and AHLightningSniperAccountDB ~= DB then
    DB = AHLightningSniperAccountDB
  elseif type(DB) == string.char(116,97,98,108,101) and type(AHLightningSniperAccountDB) ~= string.char(116,97,98,108,101) then
    AHLightningSniperAccountDB = DB
  end
  if type(DB) ~= string.char(116,97,98,108,101) then
    DB = {}
    AHLightningSniperAccountDB = DB
  end
  return DB
end

-- 恢复用户保存的整体音效音量（0-100）；未设置时不改动游戏原音量。
if tonumber(DB.soundVolume) and type(SetCVar)==string.char(102,117,110,99,116,105,111,110) then SetCVar(string.char(83,111,117,110,100,95,83,70,88,86,111,108,117,109,101), tostring(math.max(0, math.min(100, tonumber(DB.soundVolume))) / 100)) end
local state, activeItemID, candidate, quote = string.char(73,68,76,69), nil, nil, nil
local autoSniping, autoInterval, autoNextScanAt = false, tonumber(DB.autoInterval) or 1.0, 0
local bruteMode=DB.bruteMode==true
local bruteQuantity=tonumber(DB.bruteQuantity) or 3
local bruteRequestCount=0
local autoHarvestNumerator=tonumber(DB.autoHarvestNumerator) or 2
local autoTolerancePercent=tonumber(DB.autoTolerancePercent) or 10
if autoHarvestNumerator<1 or autoHarvestNumerator>4 or autoHarvestNumerator%1~=0 then autoHarvestNumerator=2 end
if autoTolerancePercent~=1 and autoTolerancePercent~=5 and autoTolerancePercent~=10 and autoTolerancePercent~=15 and autoTolerancePercent~=20 then autoTolerancePercent=10 end
if bruteQuantity~=3 and bruteQuantity~=5 and bruteQuantity~=10 and bruteQuantity~=20 and bruteQuantity~=50 and bruteQuantity~=100 and bruteQuantity~=200 then bruteQuantity=3 end
if autoInterval~=0.3 and autoInterval~=0.5 and autoInterval~=1.0 then autoInterval=1.0 end
DB.autoMinQuantity2 = DB.autoMinQuantity2 == true
local autoButton, intervalButton, minQuantityCheckbox, bruteModeButton, bruteQuantityButton, bruteQuantityButtons
local harvestRatioButton, toleranceButton
DB.items = DB.items or {}
DB.selectedItemID = tonumber(DB.selectedItemID)

-- 显式把运行中的数据库表重新绑定到 SavedVariables 名称。
-- 游戏会在 /reload 或退出时自动序列化该全局表，无需手动调用保存 API。
local function SaveDB()
  SyncAccountDB()
  DB.items = DB.items or {}
  DB.selectedItemID = tonumber(DB.selectedItemID)
  AHLightningSniperAccountDB = DB
end
local LoadDB, Refresh
local currentSearchItemID = nil
local currentSearchItemName = nil
-- 每次狙击搜索递增序号；候选绑定到产生它的搜索轮次，避免复用旧候选。
local searchSequence, searchStartedAt = 0, 0
local lastSearchText = nil
local searchPollElapsed = 0
local searchPreviewText = nil
local listRows = {}
local SetPriceBoxes
local ResolveItemID
local stateStarted, ahIsOpen, bindingActive = 0, false, false
local bindingOwner = CreateFrame(string.char(70,114,97,109,101), string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,66,105,110,100,105,110,103,79,119,110,101,114), UIParent)
bindingOwner:Show()

local function Say(s,kind)
  if not DEFAULT_CHAT_FRAME then return end
  local message=tostring(s)
  if not kind then
    if message:find(string.char(232,180,173,228,185,176,230,136,144,229,138,159),1,true) then
      kind=string.char(115,117,99,99,101,115,115)
    elseif message:find(string.char(229,164,177,232,180,165),1,true) or message:find(string.char(233,148,153,232,175,175),1,true)
      or message:find(string.char(230,148,190,229,188,131),1,true) or message:find(string.char(232,182,133,230,151,182),1,true)
      or message:find(string.char(228,184,141,229,143,175,231,148,168),1,true) or message:find(string.char(230,156,170,232,180,173,228,185,176),1,true)
      or message:find(string.char(230,151,160,230,179,149),1,true) or message:find(string.char(230,151,160,230,149,136),1,true) then
      kind=string.char(101,114,114,111,114)
    end
  end
  local color=(kind==string.char(101,114,114,111,114) and string.char(124,99,102,102,102,102,51,51,51,51)) or (kind==string.char(115,117,99,99,101,115,115) and string.char(124,99,102,102,102,102,102,102,48,48)) or string.char(124,99,102,102,102,102,102,102,102,102)
  DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. color .. message .. string.char(124,114))
end

-- 授权系统：激活码自生成日起 7 天内可使用；成功激活后账号级长期保存。
local LICENSE_EXPIRES_AT = 1797981704 -- 2026-12-22 23:21:44 UTC (generated 2026-12-15 23:21:44 UTC)
local LICENSE_CODES = {
  [string.char(52,70,83,72,81,71,88,52,82,77,82,55,89,90,78,67,78,72,87,50,87,88,76,80,70,80,51,76,54,78,72,76)] = { tier=string.char(112,118,112,95,104,111,114,100,101), realmType=string.char(80,86,80), faction=string.char(72,111,114,100,101) },
  [string.char(84,57,88,52,90,82,71,89,53,85,88,53,89,75,81,72,68,78,68,65,50,80,89,87,83,54,51,88,76,75,90,76)] = { tier=string.char(112,118,112,95,104,111,114,100,101), realmType=string.char(80,86,80), faction=string.char(72,111,114,100,101) },
  [string.char(81,54,78,76,83,70,81,56,90,90,50,57,87,68,78,57,50,84,54,78,67,89,83,83,87,81,70,88,85,88,82,76)] = { tier=string.char(112,118,112,95,104,111,114,100,101), realmType=string.char(80,86,80), faction=string.char(72,111,114,100,101) },
  [string.char(90,83,85,75,80,52,74,74,54,66,77,84,86,51,50,83,89,71,71,54,82,57,54,77,90,84,83,87,68,90,53,51)] = { tier=string.char(112,118,112,95,104,111,114,100,101), realmType=string.char(80,86,80), faction=string.char(72,111,114,100,101) },
  [string.char(66,87,87,56,78,55,65,88,80,65,88,56,89,86,90,65,77,80,50,70,82,50,55,69,86,88,51,67,75,55,87,52)] = { tier=string.char(112,118,112,95,104,111,114,100,101), realmType=string.char(80,86,80), faction=string.char(72,111,114,100,101) },

  [string.char(67,52,71,52,83,89,66,57,54,55,72,72,56,80,56,72,70,83,50,70,80,74,74,69,50,76,55,86,57,68,85,52)] = { tier=string.char(112,118,112,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,80), faction=string.char(65,108,108,105,97,110,99,101) },
  [string.char(52,68,70,76,76,89,76,65,57,67,70,82,53,90,85,50,67,68,86,72,78,77,78,55,57,74,82,86,65,87,84,84)] = { tier=string.char(112,118,112,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,80), faction=string.char(65,108,108,105,97,110,99,101) },
  [string.char(54,90,54,75,85,71,53,80,76,88,75,74,76,54,56,56,88,85,56,70,52,88,67,53,82,82,55,66,66,89,56,70)] = { tier=string.char(112,118,112,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,80), faction=string.char(65,108,108,105,97,110,99,101) },
  [string.char(84,52,71,82,71,66,70,89,54,65,69,81,67,90,90,65,90,54,57,84,86,87,72,56,89,88,66,69,66,54,74,77)] = { tier=string.char(112,118,112,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,80), faction=string.char(65,108,108,105,97,110,99,101) },
  [string.char(83,69,83,57,51,88,52,72,65,51,80,83,89,84,77,54,80,70,68,70,52,71,78,86,69,53,85,84,81,71,57,83)] = { tier=string.char(112,118,112,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,80), faction=string.char(65,108,108,105,97,110,99,101) },

  [string.char(84,87,75,81,76,86,78,66,76,57,57,53,90,87,78,77,75,55,55,67,75,67,82,52,89,76,85,57,83,83,54,69)] = { tier=string.char(112,118,101,95,104,111,114,100,101), realmType=string.char(80,86,69), faction=string.char(72,111,114,100,101) },
  [string.char(85,84,70,89,51,66,74,67,65,82,53,56,65,52,75,71,88,68,54,78,86,87,68,57,52,85,74,51,89,85,84,78)] = { tier=string.char(112,118,101,95,104,111,114,100,101), realmType=string.char(80,86,69), faction=string.char(72,111,114,100,101) },
  [string.char(51,54,75,56,74,85,90,74,52,68,72,88,66,71,57,81,74,87,90,81,54,51,78,71,83,68,65,89,83,52,57,75)] = { tier=string.char(112,118,101,95,104,111,114,100,101), realmType=string.char(80,86,69), faction=string.char(72,111,114,100,101) },
  [string.char(85,54,89,80,80,65,68,85,75,88,80,72,50,65,66,80,77,66,50,77,82,69,83,87,56,65,89,68,71,74,50,72)] = { tier=string.char(112,118,101,95,104,111,114,100,101), realmType=string.char(80,86,69), faction=string.char(72,111,114,100,101) },
  [string.char(84,89,54,76,84,90,67,86,74,54,51,75,87,68,77,77,89,56,87,54,75,74,50,83,88,74,71,81,76,74,86,88)] = { tier=string.char(112,118,101,95,104,111,114,100,101), realmType=string.char(80,86,69), faction=string.char(72,111,114,100,101) },

  [string.char(84,74,69,51,84,53,74,83,75,86,80,68,87,80,76,66,69,78,67,86,87,70,81,57,55,67,90,67,65,76,50,82)] = { tier=string.char(112,118,101,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,69), faction=string.char(65,108,108,105,97,110,99,101) },
  [string.char(56,57,80,82,85,72,77,53,57,57,55,72,75,56,56,66,83,50,84,78,86,57,86,90,54,77,53,55,77,72,57,50)] = { tier=string.char(112,118,101,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,69), faction=string.char(65,108,108,105,97,110,99,101) },
  [string.char(50,71,52,69,50,54,72,56,57,90,76,82,88,50,84,57,86,57,50,83,80,81,81,86,53,78,57,83,76,65,82,75)] = { tier=string.char(112,118,101,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,69), faction=string.char(65,108,108,105,97,110,99,101) },
  [string.char(50,54,86,56,89,88,86,71,65,69,86,57,71,71,55,74,71,51,55,55,85,85,80,55,86,83,76,57,54,80,52,81)] = { tier=string.char(112,118,101,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,69), faction=string.char(65,108,108,105,97,110,99,101) },
  [string.char(80,77,69,85,70,53,90,87,81,69,76,66,76,71,72,75,86,78,52,88,80,51,69,76,87,86,55,66,56,68,54,68)] = { tier=string.char(112,118,101,95,97,108,108,105,97,110,99,101), realmType=string.char(80,86,69), faction=string.char(65,108,108,105,97,110,99,101) },

  [string.char(68,76,71,53,67,76,88,89,80,56,89,68,89,81,55,85,57,55,87,75,54,70,66,51,70,55,55,81,50,56,74,84)] = { tier=string.char(117,110,105,118,101,114,115,97,108) },
  [string.char(53,84,88,67,81,89,84,52,84,50,69,76,54,51,81,53,76,68,65,71,82,53,78,75,72,74,90,83,83,69,55,81)] = { tier=string.char(117,110,105,118,101,114,115,97,108) },
  [string.char(51,54,75,53,87,71,56,70,53,68,72,86,53,76,89,56,66,87,77,77,75,67,75,65,65,51,85,86,66,55,77,53)] = { tier=string.char(117,110,105,118,101,114,115,97,108) },
  [string.char(81,87,80,54,85,65,89,85,83,66,50,89,76,74,88,72,53,53,88,87,66,75,51,70,70,84,51,72,87,89,87,75)] = { tier=string.char(117,110,105,118,101,114,115,97,108) },
  [string.char(85,66,65,87,87,65,53,82,57,72,51,81,87,88,89,75,66,68,81,88,82,84,66,56,65,53,65,56,85,88,77,77)] = { tier=string.char(117,110,105,118,101,114,115,97,108) },
}
-- 无限服规则集识别：实测 PVP=14、PVE=15。
-- 不依赖已被无限服屏蔽的 GetRealmName / GetRealmID。
local function CurrentRealmType()
  local rules = C_GameRules
  if type(rules) ~= string.char(116,97,98,108,101) or type(rules.GetCurrentGameModeRecordID) ~= string.char(102,117,110,99,116,105,111,110) then
    return nil
  end
  local ok, recordID = pcall(rules.GetCurrentGameModeRecordID)
  if not ok then return nil end
  recordID = tonumber(recordID)
  if recordID == 14 then return string.char(80,86,80) end
  if recordID == 15 then return string.char(80,86,69) end
  return nil
end

-- 无限服实测 UnitFactionGroup 返回 Horde / Alliance。
local function CurrentFaction()
  if type(UnitFactionGroup) ~= string.char(102,117,110,99,116,105,111,110) then return nil end
  local ok, faction = pcall(UnitFactionGroup, string.char(112,108,97,121,101,114))
  if not ok or type(faction) ~= string.char(115,116,114,105,110,103) then return nil end
  if faction == string.char(72,111,114,100,101) or faction == string.char(104,111,114,100,101) then return string.char(72,111,114,100,101) end
  if faction == string.char(65,108,108,105,97,110,99,101) or faction == string.char(97,108,108,105,97,110,99,101) then return string.char(65,108,108,105,97,110,99,101) end
  return nil
end

-- 专用码只在激活时校验当前角色；激活记录保存在账号级数据库，成功后长期有效。
local function LicensePermitsCurrentCharacter(license)
  if type(license) ~= string.char(116,97,98,108,101) then return false end
  if license.tier == string.char(117,110,105,118,101,114,115,97,108) then return true end
  local faction = CurrentFaction()
  if not faction or type(license.faction) ~= string.char(115,116,114,105,110,103)
    or string.lower(faction) ~= string.lower(license.faction) then return false end
  local realmType = CurrentRealmType()
  if not realmType or type(license.realmType) ~= string.char(115,116,114,105,110,103)
    or string.upper(realmType) ~= string.upper(license.realmType) then return false end
  return true
end

-- 多环境授权分别保存：PVP部落、PVP联盟、PVE部落、PVE联盟互不覆盖。
-- 兼容旧版本单条 DB.license：首次升级时迁移到对应授权槽位。
DB.licenses = type(DB.licenses) == string.char(116,97,98,108,101) and DB.licenses or {}
if type(DB.license) == string.char(116,97,98,108,101) then
  local oldTier = DB.license.tier
  if oldTier == string.char(117,110,105,118,101,114,115,97,108) or oldTier == string.char(112,118,112,95,104,111,114,100,101) or oldTier == string.char(112,118,112,95,97,108,108,105,97,110,99,101)
    or oldTier == string.char(112,118,101,95,104,111,114,100,101) or oldTier == string.char(112,118,101,95,97,108,108,105,97,110,99,101) then
    if type(DB.licenses[oldTier]) ~= string.char(116,97,98,108,101) then
      DB.licenses[oldTier] = DB.license
    end
  end
  DB.license = nil
  AHLightningSniperAccountDB = DB
end

local function HasValidLicense()
  SyncAccountDB()
  local licenses = DB.licenses
  if type(licenses) ~= string.char(116,97,98,108,101) then return false end

  -- 通用授权不限制规则集和阵营。
  local universal = licenses.universal
  if type(universal) == string.char(116,97,98,108,101) and universal.tier == string.char(117,110,105,118,101,114,115,97,108) then
    return true
  end

  local realmType = CurrentRealmType()
  local faction = CurrentFaction()
  if not realmType or not faction then return false end

  local key = string.lower(realmType) .. string.char(95) .. string.lower(faction)
  local license = licenses[key]
  return type(license) == string.char(116,97,98,108,101)
    and license.tier == key
    and LicensePermitsCurrentCharacter(license)
end

local activationFrame=CreateFrame(string.char(70,114,97,109,101),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,65,99,116,105,118,97,116,105,111,110,70,114,97,109,101),UIParent)
activationFrame:SetSize(390,190)
activationFrame:SetPoint(string.char(67,69,78,84,69,82),UIParent,string.char(67,69,78,84,69,82),0,0)
activationFrame:SetFrameStrata(string.char(68,73,65,76,79,71))
activationFrame:SetClampedToScreen(true)
activationFrame:EnableMouse(true)
activationFrame:Hide()
if activationFrame.SetBackdrop then
  activationFrame:SetBackdrop({
    bgFile="Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile="Interface\\Tooltips\\UI-Tooltip-Border",
    tile=true,tileSize=16,edgeSize=16,
    insets={left=4,right=4,top=4,bottom=4}
  })
  activationFrame:SetBackdropColor(0.008,0.006,0.003,1)
  activationFrame:SetBackdropBorderColor(0.78,0.58,0.20,1)
end
local activationTitle=activationFrame:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,78,111,114,109,97,108,76,97,114,103,101))
activationTitle:SetPoint(string.char(84,79,80),activationFrame,string.char(84,79,80),0,-24)
activationTitle:SetText(string.char(124,99,102,102,102,102,100,52,53,99,233,169,172,229,176,143,230,133,167,230,139,141,229,141,150,231,139,153,229,135,187,239,189,156,230,191,128,230,180,187,124,114))
local activationInput=CreateFrame(string.char(69,100,105,116,66,111,120),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,65,99,116,105,118,97,116,105,111,110,73,110,112,117,116),activationFrame,string.char(73,110,112,117,116,66,111,120,84,101,109,112,108,97,116,101))
activationInput:SetSize(300,32)
activationInput:SetPoint(string.char(84,79,80),activationFrame,string.char(84,79,80),0,-66)
activationInput:SetAutoFocus(false)
activationInput:SetMaxLetters(40)
activationInput:SetFontObject(GameFontHighlightLarge)
activationInput:SetJustifyH(string.char(67,69,78,84,69,82))
activationInput:SetTextInsets(8,8,0,0)
local activationButton=CreateFrame(string.char(66,117,116,116,111,110),nil,activationFrame,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
activationButton:SetSize(110,28)
activationButton:SetPoint(string.char(84,79,80),activationInput,string.char(66,79,84,84,79,77),0,-12)
activationButton:SetText(string.char(230,191,128,230,180,187))
local activationStatus=activationFrame:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116))
activationStatus:SetPoint(string.char(84,79,80),activationButton,string.char(66,79,84,84,79,77),0,-10)
activationStatus:SetWidth(350)
activationStatus:SetJustifyH(string.char(67,69,78,84,69,82))
activationStatus:SetText("")
local function ShowActivationUI(message)
  -- 激活窗口置于最高界面层，避免与稍后创建的狙击面板重叠。
  activationFrame:SetFrameStrata(string.char(70,85,76,76,83,67,82,69,69,78,95,68,73,65,76,79,71))
  activationFrame:SetFrameLevel(UIParent:GetFrameLevel()+100)
  activationFrame:Show()
  if message then activationStatus:SetText(message) end
  if _G.AHLightningSniperPanel then _G.AHLightningSniperPanel:Hide() end
end
local function ActivateLicense()
  local code=(activationInput:GetText() or ""):upper():gsub(string.char(91,37,115,37,45,93),"")
  local license=LICENSE_CODES[code]
  if not license then
    activationStatus:SetText(string.char(124,99,102,102,102,102,51,51,51,51,230,191,128,230,180,187,231,160,129,233,148,153,232,175,175,239,188,140,232,175,183,232,129,148,231,179,187,233,169,172,229,176,143,230,133,167,32,86,88,239,188,154,115,104,111,119,45,122,107,51,49,48,124,114))
    return
  end
  if type(time)~=string.char(102,117,110,99,116,105,111,110) or time()>LICENSE_EXPIRES_AT then
    activationStatus:SetText(string.char(124,99,102,102,102,102,51,51,51,51,230,191,128,230,180,187,231,160,129,229,183,178,232,191,135,230,156,159,239,188,140,232,175,183,232,129,148,231,179,187,86,88,239,188,154,115,104,111,119,45,122,107,51,49,48,239,188,136,233,169,172,229,176,143,228,188,154,239,188,137,124,114))
    return
  end
  if license.tier~=string.char(117,110,105,118,101,114,115,97,108) then
    local faction=CurrentFaction()
    if not faction then
      activationStatus:SetText(string.char(124,99,102,102,102,102,51,51,51,51,230,151,160,230,179,149,232,175,134,229,136,171,229,189,147,229,137,141,233,152,181,232,144,165,239,188,140,232,175,183,232,129,148,231,179,187,86,88,239,188,154,115,104,111,119,45,122,107,51,49,48,239,188,136,233,169,172,229,176,143,228,188,154,239,188,137,124,114))
      return
    end
    if faction~=license.faction then
      activationStatus:SetText(string.char(124,99,102,102,102,102,51,51,51,51,230,191,128,230,180,187,231,160,129,228,184,142,229,189,147,229,137,141,233,152,181,232,144,165,228,184,141,229,140,185,233,133,141,124,114))
      return
    end
    local realmType=CurrentRealmType()
    if not realmType then
      activationStatus:SetText(string.char(124,99,102,102,102,102,51,51,51,51,230,151,160,230,179,149,232,175,134,229,136,171,229,189,147,229,137,141,230,156,141,229,138,161,229,153,168,231,177,187,229,158,139,239,188,140,232,175,183,232,129,148,231,179,187,86,88,239,188,154,115,104,111,119,45,122,107,51,49,48,239,188,136,233,169,172,229,176,143,228)..string.char(188,154,239,188,137,124,114))
      return
    end
    if realmType~=license.realmType then
      activationStatus:SetText(string.char(124,99,102,102,102,102,51,51,51,51,230,191,128,230,180,187,231,160,129,228,184,142,229,189,147,229,137,141,230,156,141,229,138,161,229,153,168,231,177,187,229,158,139,228,184,141,229,140,185,233,133,141,124,114))
      return
    end
  end
  DB.licenses = type(DB.licenses) == string.char(116,97,98,108,101) and DB.licenses or {}
  -- 只写入当前授权槽位，不覆盖账号内其他规则集/阵营的授权。
  DB.licenses[license.tier]={
    tier=license.tier,
    realmType=license.realmType,
    faction=license.faction,
    activatedAt=type(time)==string.char(102,117,110,99,116,105,111,110) and time() or 0,
  }
  SaveDB()
  activationStatus:SetText(string.char(124,99,102,102,51,51,102,102,54,54,230,191,128,230,180,187,230,136,144,229,138,159,239,188,129,124,114))
  activationFrame:Hide()
  if _G.AuctionHouseFrame and _G.AuctionHouseFrame.IsShown and _G.AuctionHouseFrame:IsShown() then
    ahIsOpen=true
    if LoadDB then LoadDB(false) end
    if Refresh then Refresh() end
  end
end
activationButton:SetScript(string.char(79,110,67,108,105,99,107),ActivateLicense)
activationInput:SetScript(string.char(79,110,69,110,116,101,114,80,114,101,115,115,101,100),function(self) self:ClearFocus(); ActivateLicense() end)

local function PriceCap(item)
  if not item then return 0 end
  return math.max(0, math.floor((tonumber(item.gold) or 0)*10000 + (tonumber(item.silver) or 0)*100 + (tonumber(item.copper) or 0)))
end
-- 传统模式按可配置容忍比例放宽服务器实际平均单价；暴力模式仍使用原始最高限价。
local function TraditionalQuoteLimit(cap,percent)
  percent=tonumber(percent) or autoTolerancePercent
  return math.floor((tonumber(cap) or 0)*(1+percent/100))
end
local function SplitMoney(v)
  v=math.max(0,math.floor(tonumber(v) or 0))
  return math.floor(v/10000),math.floor((v%10000)/100),v%100
end
local function FindListItem(id)
  for i,item in ipairs(DB.items) do if tonumber(item.itemID)==tonumber(id) then return item,i end end
end
local function Money(v)
  v=math.max(0,math.floor(tonumber(v) or 0))
  local g,s,c=math.floor(v/10000),math.floor((v%10000)/100),v%100
  if g>0 then return string.format(string.char(37,100,103,32,37,100,115,32,37,100,99),g,s,c) end
  if s>0 then return string.format(string.char(37,100,115,32,37,100,99),s,c) end
  return string.format(string.char(37,100,99),c)
end
local function ItemName(id)
  if C_Item and C_Item.GetItemNameByID then local n=C_Item.GetItemNameByID(id); if n then return n end end
  if GetItemInfo then local n=GetItemInfo(id); if n then return n end end
  return string.char(231,137,169,229,147,129,73,68,32)..tostring(id)
end
-- 从客户端物品缓存读取真实物品图标；缓存尚未就绪时使用问号图标兜底。
local function ItemIcon(id)
  id=tonumber(id)
  if not id then return "Interface\\Icons\\INV_Misc_QuestionMark" end
  local icon
  if C_Item and type(C_Item.GetItemIconByID)==string.char(102,117,110,99,116,105,111,110) then
    local ok,value=pcall(C_Item.GetItemIconByID,id)
    if ok then icon=value end
  end
  if not icon and type(GetItemIcon)==string.char(102,117,110,99,116,105,111,110) then
    local ok,value=pcall(GetItemIcon,id)
    if ok then icon=value end
  end
  if not icon and type(GetItemInfo)==string.char(102,117,110,99,116,105,111,110) then
    local ok,_,_,_,_,_,_,_,_,value=pcall(GetItemInfo,id)
    if ok then icon=value end
  end
  return icon or "Interface\\Icons\\INV_Misc_QuestionMark"
end
local function Reset(msg,kind,immediateAutoScan)
  state,activeItemID,candidate,quote=string.char(73,68,76,69),nil,nil,nil; stateStarted=0
  -- 普通扫描结束仍按设置间隔继续；购买失败/超时可立即恢复扫描。
  if autoSniping and ahIsOpen then autoNextScanAt=GetTime()+(immediateAutoScan and 0 or autoInterval) end
  if msg then Say(msg,kind) end
end
local function SelectedItem()
  local id=tonumber(DB.selectedItemID)
  if not id then return nil end
  return FindListItem(id)
end
local RefreshList
local function Usable(b)
  if not b or type(b.Click)~=string.char(102,117,110,99,116,105,111,110) then return false end
  if b.IsObjectType and not b:IsObjectType(string.char(66,117,116,116,111,110)) then return false end
  if b.IsShown and not b:IsShown() then return false end
  if b.IsEnabled and not b:IsEnabled() then return false end
  return true
end
local function SearchEditBox()
  local ah,browse=_G.AuctionHouseFrame,_G.AuctionFrame
  local candidates={
    ah and ah.SearchBar and ah.SearchBar.SearchBox and ah.SearchBar.SearchBox.EditBox,
    ah and ah.SearchBar and ah.SearchBar.SearchBox,
    ah and ah.BrowseFrame and ah.BrowseFrame.SearchBar and ah.BrowseFrame.SearchBar.SearchBox and ah.BrowseFrame.SearchBar.SearchBox.EditBox,
    ah and ah.BrowseFrame and ah.BrowseFrame.SearchBar and ah.BrowseFrame.SearchBar.SearchBox,
    ah and ah.BrowseFrame and ah.BrowseFrame.SearchBox,
    browse and browse.SearchBox,
    _G.AuctionFrameBrowse and _G.AuctionFrameBrowse.SearchBox,
    _G.AuctionFrameBrowseSearchBox,
    _G.BrowseName
  }
  for i=1,#candidates do
    local box=candidates[i]
    if box and type(box.GetText)==string.char(102,117,110,99,116,105,111,110) and type(box.SetText)==string.char(102,117,110,99,116,105,111,110) then return box end
  end
end
local function SearchText()
  local box=SearchEditBox()
  if box then
    local ok,value=pcall(box.GetText,box)
    if ok and type(value)==string.char(115,116,114,105,110,103) and value:match(string.char(37,83)) then return value end
  end
end
local function SetSearchText(value)
  local box=SearchEditBox()
  if not box then return false end
  local ok=pcall(box.SetText,box,tostring(value or ""))
  if ok then
    if box.ClearFocus then box:ClearFocus() end
    return true
  end
  return false
end
ResolveItemID=function(searchText)
  if not searchText then return nil end
  searchText=tostring(searchText)
  -- 完整物品链接是最可靠的来源。
  local id=tonumber(searchText:match(string.char(124,72,105,116,101,109,58,40,37,100,43,41)))
  if id then return id end
  -- 不同客户端对 GetItemInfoInstant(name) 的支持不一致，依次尝试名称查询。
  if type(GetItemInfoInstant)==string.char(102,117,110,99,116,105,111,110) then
    local ok,a=pcall(GetItemInfoInstant,searchText)
    if ok and tonumber(a) then return tonumber(a) end
  end
  if C_Item and type(C_Item.GetItemInfoInstant)==string.char(102,117,110,99,116,105,111,110) then
    local ok,a=pcall(C_Item.GetItemInfoInstant,searchText)
    if ok and tonumber(a) then return tonumber(a) end
  end
  -- Forever 搜索框可能只接收物品名称。此时从玩家背包反查同名物品的真实 ID。
  local bags=C_Container
  local getSlots=bags and bags.GetContainerNumSlots
  local getID=bags and bags.GetContainerItemID
  local getLink=bags and bags.GetContainerItemLink
  if type(getSlots)~=string.char(102,117,110,99,116,105,111,110) then getSlots=GetContainerNumSlots end
  if type(getID)~=string.char(102,117,110,99,116,105,111,110) then getID=GetContainerItemID end
  if type(getLink)~=string.char(102,117,110,99,116,105,111,110) then getLink=GetContainerItemLink end
  if type(getSlots)==string.char(102,117,110,99,116,105,111,110) and type(getID)==string.char(102,117,110,99,116,105,111,110) then
    for bag=0,NUM_BAG_SLOTS or 4 do
      local okSlots,count=pcall(getSlots,bag)
      if okSlots and tonumber(count) then
        for slot=1,count do
          local okID,bagID=pcall(getID,bag,slot)
          bagID=okID and tonumber(bagID) or nil
          if bagID then
            local bagName
            if type(getLink)==string.char(102,117,110,99,116,105,111,110) then
              local okLink,link=pcall(getLink,bag,slot)
              if okLink and link then bagName=link:match(string.char(124,104,37,91,40,46,45,41,37,93,124,104)) end
            end
            if not bagName then bagName=ItemName(bagID) end
            if bagName and bagName==searchText then return bagID end
          end
        end
      end
    end
  end
  -- 最后尝试由缓存物品信息解析名称。
  if type(GetItemInfo)==string.char(102,117,110,99,116,105,111,110) then
    local ok,name,link=pcall(GetItemInfo,searchText)
    if ok then
      local found=tonumber(link and link:match(string.char(124,72,105,116,101,109,58,40,37,100,43,41)))
      if found then return found end
    end
  end
  return nil
end
local function NameFromSearchText(searchText,id)
  local name=searchText and tostring(searchText):match(string.char(124,104,37,91,40,46,45,41,37,93,124,104))
  if name and name~="" then return name end
  return id and ItemName(id) or nil
end
local function Cheapest(id,minQuantity)
  if not C_AuctionHouse or not C_AuctionHouse.GetNumCommoditySearchResults or not C_AuctionHouse.GetCommoditySearchResultInfo then return nil,string.char(229,189,147,229,137,141,229,174,162,230,136,183,231,171,175,231,188,186,229,176,145,229,149,134,229,147,129,230,139,141,229,141,150,232,161,140,230,159,165,232,175,162,230,142,165,229,143,163,227,128,130) end
  local n=C_AuctionHouse.GetNumCommoditySearchResults(id) or 0
  if n<1 then return nil,string.char(229,189,147,229,137,141,230,144,156,231,180,162,230,178,161,230,156,137,229,149,134,229,147,129,231,187,147,230,158,156,227,128,130) end
  local best
  for i=1,n do
    local info=C_AuctionHouse.GetCommoditySearchResultInfo(id,i)
    if info and not info.containsOwnerItem then
      local unitPrice=tonumber(info.unitPrice)
      local quantity=tonumber(info.quantity)
      if unitPrice and quantity and quantity>0
        and (not minQuantity or quantity>=minQuantity)
        and (not best or unitPrice<best.unitPrice) then
        best={unitPrice=unitPrice,quantity=quantity}
      end
    end
  end
  if not best then return nil,string.char(230,178,161,230,156,137,229,143,175,232,180,173,228,185,176,231,154,132,230,156,137,230,149,136,230,140,130,229,141,149,227,128,130) end
  return best
end
local function SearchAuctionHouseUI(itemID,itemName)
  local ah=_G.AuctionHouseFrame
  local name=tostring(itemName or ItemName(itemID) or "")
  if not ah or not ah:IsShown() then
    Say(string.char(229,183,178,232,175,134,229,136,171,231,137,169,229,147,129,239,188,140,228,189,134,32,65,117,99,116,105,111,110,72,111,117,115,101,70,114,97,109,101,32,230,156,170,230,152,190,231,164,186,239,188,155,230,151,160,230,179,149,229,136,183,230,150,176,230,139,141,229,141,150,232,161,140,233,161,181,233,157,162,227)..string.char(128,130))
    return false
  end
  -- 先切换到购买/浏览页面。部分客户端在其他页签下 SearchBar 虽存在但不可用。
  if ah.SetDisplayMode and AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy then
    local ok,err=pcall(ah.SetDisplayMode,ah,AuctionHouseFrameDisplayMode.Buy)
    if not ok then Say(string.char(229,136,135,230,141,162,230,139,141,229,141,150,232,161,140,232,180,173,228,185,176,233,161,181,233,157,162,229,164,177,232,180,165,239,188,154)..tostring(err)); return false end
  end
  local bar=ah.SearchBar
  if not bar then
    Say(string.char(230,139,141,229,141,150,232,161,140,232,180,173,228,185,176,233,161,181,233,157,162,230,178,161,230,156,137,32,83,101,97,114,99,104,66,97,114,239,188,155,229,189,147,229,137,141,229,174,162,230,136,183,231,171,175,32,85,73,32,231,187,147,230,158,132,228,184,142,233,162,132,230,156,159,228,184,141,229,144,140)..string.char(227,128,130))
    return false
  end
  -- 优先调用 AuctionHouseFrame 的公开方法，再由搜索栏执行 StartSearch。
  if type(ah.SetSearchText)==string.char(102,117,110,99,116,105,111,110) then
    local ok,result=pcall(ah.SetSearchText,ah,name)
    if not ok or result==false then
      Say(string.char(65,117,99,116,105,111,110,72,111,117,115,101,70,114,97,109,101,58,83,101,116,83,101,97,114,99,104,84,101,120,116,32,229,164,177,232,180,165,239,188,154)..tostring(result))
      return false
    end
  elseif type(bar.SetSearchText)==string.char(102,117,110,99,116,105,111,110) then
    local ok,err=pcall(bar.SetSearchText,bar,name)
    if not ok then Say(string.char(83,101,97,114,99,104,66,97,114,58,83,101,116,83,101,97,114,99,104,84,101,120,116,32,229,164,177,232,180,165,239,188,154)..tostring(err)); return false end
  elseif bar.SearchBox and type(bar.SearchBox.SetText)==string.char(102,117,110,99,116,105,111,110) then
    bar.SearchBox:SetText(name)
  else
    Say(string.char(230,139,141,229,141,150,232,161,140,230,144,156,231,180,162,230,160,143,230,178,161,230,156,137,229,143,175,231,148,168,231,154,132,230,150,135,229,173,151,232,190,147,229,133,165,230,142,167,228,187,182,227,128,130))
    return false
  end
  if type(bar.StartSearch)==string.char(102,117,110,99,116,105,111,110) then
    local ok,err=pcall(bar.StartSearch,bar)
    if not ok then Say(string.char(83,101,97,114,99,104,66,97,114,58,83,116,97,114,116,83,101,97,114,99,104,32,232,176,131,231,148,168,229,164,177,232,180,165,239,188,154)..tostring(err)); return false end
    Say(string.char(229,183,178,232,176,131,231,148,168,230,139,141,229,141,150,232,161,140,231,149,140,233,157,162,230,144,156,231,180,162,230,181,129,231,168,139,239,188,154)..name..string.char(227,128,130))
    return true
  end
  -- 最后尝试真实搜索按钮的 OnClick，而不是只改变输入框内容。
  local buttons={
    bar.SearchButton,
    bar.SearchBox and bar.SearchBox.SearchButton,
    ah.SearchButton,
    _G.AuctionHouseFrameSearchBarSearchButton
  }
  for i=1,#buttons do
    local button=buttons[i]
    if Usable(button) then
      local ok,err=pcall(button.Click,button)
      if ok then Say(string.char(229,183,178,232,167,166,229,143,145,230,139,141,229,141,150,232,161,140,230,144,156,231,180,162,230,140,137,233,146,174,239,188,154)..name..string.char(227,128,130)); return true end
    end
  end
  Say(string.char(230,144,156,231,180,162,230,150,135,229,173,151,229,183,178,229,161,171,229,133,165,239,188,140,228,189,134,230,137,190,228,184,141,229,136,176,32,83,116,97,114,116,83,101,97,114,99,104,32,230,136,150,229,143,175,231,148,168,230,144,156,231,180,162,230,140,137,233,146,174,239,188,155,230,156,170,232,131,189,231)..string.char(161,174,232,174,164,233,161,181,233,157,162,229,136,183,230,150,176,227,128,130))
  return false
end
local function SearchAuctionItem(itemID,forSniping)
  local api=C_AuctionHouse
  if not api or type(api.SendSearchQuery)~=string.char(102,117,110,99,116,105,111,110) or type(api.MakeItemKey)~=string.char(102,117,110,99,116,105,111,110) then
    Say(string.char(229,189,147,229,137,141,229,174,162,230,136,183,231,171,175,230,178,161,230,156,137,229,143,175,231,148,168,231,154,132,229,142,159,231,148,159,230,139,141,229,141,150,232,161,140,230,144,156,231,180,162,32,65,80,73,227,128,130)); return false
  end
  itemID=tonumber(itemID)
  if not itemID or itemID<=0 then Say(string.char(230,151,160,230,179,149,230,144,156,231,180,162,239,188,154,231,137,169,229,147,129,32,73,68,32,230,151,160,230,149,136,227,128,130)); return false end
  local okKey,itemKey=pcall(api.MakeItemKey,itemID)
  if not okKey or not itemKey then
    if forSniping then Reset(string.char(229,136,155,229,187,186,231,137,169,229,147,129,230,144,156,231,180,162,233,148,174,229,164,177,232,180,165,239,188,154)..tostring(itemKey))
    else Say(string.char(229,136,155,229,187,186,231,137,169,229,147,129,230,144,156,231,180,162,233,148,174,229,164,177,232,180,165,239,188,154)..tostring(itemKey)) end
    return false
  end
  if forSniping then
    searchSequence=searchSequence+1
    searchStartedAt=GetTime()
    state,activeItemID,candidate,quote=string.char(87,65,73,84,95,82,69,83,85,76,84,83),nil,nil,nil
    stateStarted=searchStartedAt
  end
  -- 恢复传统原生搜索流程：RefreshCommoditySearchResults 在当前无限服客户端
  -- 未能稳定触发本插件等待的结果事件，因此狙击搜索统一使用 SendSearchQuery。
  local ok,err=pcall(api.SendSearchQuery,itemKey,{},false)
  if not ok then
    if forSniping then
      Reset(string.char(232,176,131,231,148,168,229,142,159,231,148,159,230,144,156,231,180,162,32,65,80,73,32,229,164,177,232,180,165,239,188,154)..tostring(err))
    else
      Say(string.char(232,176,131,231,148,168,229,142,159,231,148,159,230,139,141,229,141,150,232,161,140,230,144,156,231,180,162,229,164,177,232,180,165,239,188,154)..tostring(err))
    end
    return false
  end
  return true
end
-- 购买失败后立即作废所有旧购买数据；WAIT_RESULTS 阶段禁止再次购买，
-- 只有拍卖行发出新结果更新事件后，才会重新生成 candidate。
local function RefreshAfterPurchaseFailure(itemID,message)
  itemID=tonumber(itemID)
  local wasBrute=candidate and candidate.brute
  if wasBrute then
    local currentPrice=quote and tonumber(quote.unitPrice)
    local priceText=currentPrice and (Money(currentPrice)..string.char(47,228,184,170)) or string.char(230,154,130,230,151,160,230,138,165,228,187,183)
    local reason=message or string.char(232,180,173,228,185,176,229,164,177,232,180,165)
    Reset(nil,nil,true)
    Say(string.char(230,154,180,229,138,155,229,164,177,232,180,165,32,35) .. tostring(bruteRequestCount) .. string.char(239,189,156,229,189,147,229,137,141,228,187,183,239,188,154) .. priceText .. string.char(239,189,156) .. reason,string.char(101,114,114,111,114))
  else
    Reset(message,string.char(101,114,114,111,114),true)
  end
  -- 暴力模式不自动搜索：失败后等待下一次滚轮触发。
  if not wasBrute and ahIsOpen and itemID then
    SearchAuctionItem(itemID,true)
  end
end
local function StartSearch(selected)
  if not selected then return end
  SearchAuctionItem(selected.itemID,true)
end
local function Buy(selected)
  if not selected then Reset(string.char(229,189,147,229,137,141,230,178,161,230,156,137,233,128,137,228,184,173,231,154,132,231,139,153,229,135,187,231,155,174,230,160,135,227,128,130),string.char(101,114,114,111,114)); return end
  if not candidate or state~=string.char(82,69,65,68,89) then
    Reset(string.char(229,189,147,229,137,141,230,178,161,230,156,137,229,143,175,231,148,168,231,154,132,228,189,142,228,187,183,229,128,153,233,128,137,239,188,140,232,175,183,233,135,141,230,150,176,230,144,156,231,180,162,227,128,130),string.char(101,114,114,111,114))
    return
  end
  if tonumber(candidate.itemID)~=tonumber(selected.itemID)
    or tonumber(activeItemID)~=tonumber(selected.itemID)
    or tonumber(candidate.searchSequence)~=tonumber(searchSequence) then
    Reset(string.char(229,189,147,229,137,141,228,189,142,228,187,183,229,128,153,233,128,137,228,184,141,230,152,175,233,128,137,228,184,173,231,155,174,230,160,135,239,188,140,229,183,178,230,148,190,229,188,131,232,180,173,228,185,176,227,128,130),string.char(101,114,114,111,114))
    return
  end
  -- 使用搜索结果返回时记录的挂单，不再二次扫描/重新搜索。
  -- READY 有效期由 OnUpdate 和此处双重保护，防止按键恰好落在过期边界。
  if GetTime()-(tonumber(candidate.foundAt) or stateStarted)>1.5 then
    if autoSniping then
      Reset()
    else
      Reset(string.char(228,189,142,228,187,183,231,187,147,230,158,156,229,183,178,232,191,135,230,156,159,239,188,136,232,182,133,232,191,135,32,49,46,53,32,231,167,146,239,188,137,239,188,140,232,175,183,233,135,141,230,150,176,230,144,156,231,180,162,227,128,130),string.char(101,114,114,111,114))
    end
    return
  end
  local cap=PriceCap(selected)
  if cap<=0 then Reset(string.char(232,175,183,229,133,136,228,184,186,229,189,147,229,137,141,230,184,133,229,141,149,231,137,169,229,147,129,232,174,190,231,189,174,229,164,167,228,186,142,32,48,32,231,154,132,230,156,128,233,171,152,229,141,149,228,187,183,227,128,130),string.char(101,114,114,111,114)); return end
  if cap~=tonumber(candidate.cap) or tonumber(candidate.listedUnitPrice)>=cap then
    Reset(string.char(230,156,128,233,171,152,233,153,144,228,187,183,229,183,178,229,143,152,229,140,150,230,136,150,229,128,153,233,128,137,228,187,183,230,160,188,228,184,141,229,134,141,231,172,166,229,144,136,230,157,161,228,187,182,239,188,140,232,175,183,233,135,141,230,150,176,230,144,156,231,180,162,227,128,130),string.char(101,114,114,111,114))
    return
  end
  local requestAt=GetTime()
  local foundAt=tonumber(candidate.foundAt) or requestAt
  local requestDelay=math.max(0,requestAt-foundAt)
  state,stateStarted=string.char(66,85,89,73,78,71),requestAt
  candidate.buyStartedAt=requestAt
  local failedItemID=candidate.itemID
  local requestItemID,requestQuantity=candidate.itemID,candidate.quantity
  local ok,e=pcall(C_AuctionHouse.StartCommoditiesPurchase,requestItemID,requestQuantity)
  if not ok then RefreshAfterPurchaseFailure(failedItemID,autoSniping and string.char(232,180,173,228,185,176,232,175,183,230,177,130,229,164,177,232,180,165,239,188,140,231,187,167,231,187,173,230,144,156,231,180,162,227,128,130) or (string.char(229,143,145,232,181,183,232,180,173,228,185,176,230,138,165,228,187,183,229,164,177,232,180,165,239,188,154)..tostring(e))); return end
  if not autoSniping then Say(string.char(229,183,178,232,175,183,230,177,130,232,180,173,228,185,176,32)..ItemName(requestItemID)..string.char(32,195,151)..requestQuantity..string.char(239,188,140,230,173,163,229,156,168,230,160,184,229,175,185,230,156,141,229,138,161,229,153,168,230,138,165,228,187,183,227,128,130)) end
end
local function StartBrutePurchase(selected)
  if not selected then Say(string.char(230,154,180,229,138,155,230,168,161,229,188,143,239,188,154,232,175,183,229,133,136,229,156,168,231,139,153,229,135,187,230,184,133,229,141,149,228,184,173,233,128,137,228,184,173,231,155,174,230,160,135,227,128,130),string.char(101,114,114,111,114)); return end
  local cap=PriceCap(selected)
  if cap<=0 then Say(string.char(230,154,180,229,138,155,230,168,161,229,188,143,239,188,154,232,175,183,229,133,136,232,174,190,231,189,174,229,164,167,228,186,142,32,48,32,231,154,132,230,156,128,233,171,152,229,141,149,228,187,183,227,128,130),string.char(101,114,114,111,114)); return end
  if not C_AuctionHouse or type(C_AuctionHouse.StartCommoditiesPurchase)~=string.char(102,117,110,99,116,105,111,110) then
    Say(string.char(229,189,147,229,137,141,229,174,162,230,136,183,231,171,175,230,178,161,230,156,137,229,143,175,231,148,168,231,154,132,229,149,134,229,147,129,232,180,173,228,185,176,230,142,165,229,143,163,227,128,130),string.char(101,114,114,111,114)); return
  end
  -- 不读取搜索结果，直接按预设数量请求服务器报价；仅由暴力模式滚轮硬件事件触发。
  searchSequence=searchSequence+1
  activeItemID=tonumber(selected.itemID)
  candidate={
    itemID=tonumber(selected.itemID), quantity=bruteQuantity, cap=cap,
    itemName=selected.name or ItemName(selected.itemID),
    listedUnitPrice=0, foundAt=GetTime(), buyStartedAt=GetTime(),
    searchSequence=searchSequence, brute=true
  }
  quote=nil
  state,stateStarted=string.char(66,85,89,73,78,71),GetTime()
  bruteRequestCount=bruteRequestCount+1
  local ok,err=pcall(C_AuctionHouse.StartCommoditiesPurchase,candidate.itemID,candidate.quantity)
  if not ok then
    RefreshAfterPurchaseFailure(candidate.itemID,string.char(232,175,183,230,177,130,229,164,177,232,180,165))
    return
  end
end
local function Hotkey()
  if bruteMode then return end
  if not HasValidLicense() then ShowActivationUI(); return end
  if not ahIsOpen then Say(string.char(230,148,182,229,136,176,229,143,179,233,148,174,230,147,141,228,189,156,239,188,140,228,189,134,230,139,141,229,141,150,232,161,140,230,156,170,230,137,147,229,188,128,227,128,130)); return end
  local selected=SelectedItem()
  if not selected then Say(string.char(231,139,153,229,135,187,230,184,133,229,141,149,230,178,161,230,156,137,233,128,137,228,184,173,231,155,174,230,160,135,239,188,140,229,143,179,233,148,174,228,184,141,228,188,154,230,137,167,232,161,140,230,144,156,231,180,162,230,136,150,232,180,173,228,185,176,227,128,130)); return end
  if state==string.char(73,68,76,69) then
    if bruteMode then StartBrutePurchase(selected) else StartSearch(selected) end
  elseif state==string.char(87,65,73,84,95,82,69,83,85,76,84,83) then Say(string.char(230,144,156,231,180,162,231,187,147,230,158,156,229,176,154,230,156,170,232,191,148,229,155,158,239,188,140,232,175,183,231,168,141,229,128,153,227,128,130))
  elseif state==string.char(82,69,65,68,89) then Buy(selected)
  elseif state==string.char(66,85,89,73,78,71) or state==string.char(67,79,78,70,73,82,77,73,78,71) then
    -- 狙击过程中忽略重复右键，不重复请求购买。
    return
  end
end
local key=CreateFrame(string.char(66,117,116,116,111,110),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,72,111,116,107,101,121,66,117,116,116,111,110),UIParent)
key:SetSize(1,1); key:SetPoint(string.char(84,79,80,76,69,70,84),UIParent,string.char(84,79,80,76,69,70,84),-100,100); key:RegisterForClicks(string.char(65,110,121,85,112)); key:SetScript(string.char(79,110,67,108,105,99,107),Hotkey); key:Show()
local function BruteWheelPurchase()
  if not bruteMode or not ahIsOpen or not HasValidLicense() then return end
  if state~=string.char(73,68,76,69) then return end
  StartBrutePurchase(SelectedItem())
end
local wheelUpButton=CreateFrame(string.char(66,117,116,116,111,110),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,87,104,101,101,108,85,112,66,117,116,116,111,110),UIParent)
wheelUpButton:SetSize(1,1); wheelUpButton:SetPoint(string.char(84,79,80,76,69,70,84),UIParent,string.char(84,79,80,76,69,70,84),-110,110)
wheelUpButton:RegisterForClicks(string.char(65,110,121,85,112)); wheelUpButton:SetScript(string.char(79,110,67,108,105,99,107),BruteWheelPurchase); wheelUpButton:Show()
local wheelDownButton=CreateFrame(string.char(66,117,116,116,111,110),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,87,104,101,101,108,68,111,119,110,66,117,116,116,111,110),UIParent)
wheelDownButton:SetSize(1,1); wheelDownButton:SetPoint(string.char(84,79,80,76,69,70,84),UIParent,string.char(84,79,80,76,69,70,84),-120,120)
wheelDownButton:RegisterForClicks(string.char(65,110,121,85,112)); wheelDownButton:SetScript(string.char(79,110,67,108,105,99,107),BruteWheelPurchase); wheelDownButton:Show()
local bindingBruteMode=nil
local function Bind(on)
  if type(SetOverrideBindingClick)~=string.char(102,117,110,99,116,105,111,110) then return end
  if bindingActive==on and (not on or bindingBruteMode==bruteMode) then return end
  if type(ClearOverrideBindings)==string.char(102,117,110,99,116,105,111,110) then pcall(ClearOverrideBindings,bindingOwner) end
  bindingActive=false
  bindingBruteMode=nil
  if on then
    bindingOwner:Show()
    local ok,err
    if bruteMode then
      ok,err=pcall(function()
        SetOverrideBindingClick(bindingOwner,true,string.char(77,79,85,83,69,87,72,69,69,76,85,80),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,87,104,101,101,108,85,112,66,117,116,116,111,110),string.char(76,101,102,116,66,117,116,116,111,110))
        SetOverrideBindingClick(bindingOwner,true,string.char(77,79,85,83,69,87,72,69,69,76,68,79,87,78),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,87,104,101,101,108,68,111,119,110,66,117,116,116,111,110),string.char(76,101,102,116,66,117,116,116,111,110))
      end)
      if not ok then Say(string.char(230,154,180,229,138,155,230,168,161,229,188,143,230,187,154,232,189,174,231,187,145,229,174,154,229,164,177,232,180,165,239,188,154)..tostring(err)) end
    else
      ok,err=pcall(SetOverrideBindingClick,bindingOwner,true,string.char(66,85,84,84,79,78,50),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,72,111,116,107,101,121,66,117,116,116,111,110),string.char(82,105,103,104,116,66,117,116,116,111,110))
      if not ok then Say(string.char(233,188,160,230,160,135,229,143,179,233,148,174,231,187,145,229,174,154,229,164,177,232,180,165,239,188,154)..tostring(err)) end
    end
    bindingActive=ok and true or false
    bindingBruteMode=bruteMode
  end
end


local panel=CreateFrame(string.char(70,114,97,109,101),string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,80,97,110,101,108),UIParent)
panel:SetSize(560,570)
panel:SetFrameStrata(string.char(68,73,65,76,79,71))
panel:SetClampedToScreen(true)
panel:EnableMouse(true)
panel:SetMovable(true)
panel:RegisterForDrag(string.char(76,101,102,116,66,117,116,116,111,110))
panel:SetScript(string.char(79,110,68,114,97,103,83,116,97,114,116),function(self) self:StartMoving() end)
panel:Hide()
-- 双重保险：任何代码路径尝试显示狙击主面板时，都必须先通过授权检查。
panel:HookScript(string.char(79,110,83,104,111,119),function(self)
  if not HasValidLicense() then
    self:Hide()
    Bind(false)
    ShowActivationUI()
  end
end)


-- 显式铺满整个面板的底色纹理，避免客户端 SetBackdrop 不生效时只显示标题栏。
local fullPanelBG=panel:CreateTexture(nil,string.char(66,65,67,75,71,82,79,85,78,68))
fullPanelBG:SetAllPoints(panel)
fullPanelBG:SetTexture("Interface\\Tooltips\\UI-Tooltip-Background")
fullPanelBG:SetVertexColor(0.008,0.006,0.003,1)

-- 深色面板背景 + 金色边框；保留对旧客户端 SetBackdrop 的兼容。
if panel.SetBackdrop then
  panel:SetBackdrop({
    bgFile="Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile="Interface\\Tooltips\\UI-Tooltip-Border",
    tile=true,tileSize=16,edgeSize=16,
    insets={left=4,right=4,top=4,bottom=4}
  })
  if panel.SetBackdropColor then panel:SetBackdropColor(0.008,0.006,0.003,1) end
  if panel.SetBackdropBorderColor then panel:SetBackdropBorderColor(0.78,0.58,0.20,1) end
end

-- 标题栏
local titleBar=panel:CreateTexture(nil,string.char(66,65,67,75,71,82,79,85,78,68))
titleBar:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),7,-7)
titleBar:SetPoint(string.char(84,79,80,82,73,71,72,84),panel,string.char(84,79,80,82,73,71,72,84),-7,-7)
titleBar:SetHeight(48)
titleBar:SetTexture("Interface\\Tooltips\\UI-Tooltip-Background")
titleBar:SetVertexColor(0.22,0.15,0.045,0.95)

local title=panel:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,78,111,114,109,97,108,72,117,103,101))
title:SetPoint(string.char(67,69,78,84,69,82),titleBar,string.char(67,69,78,84,69,82),0,0)
title:SetJustifyH(string.char(67,69,78,84,69,82))
title:SetShadowColor(0,0,0,1)
title:SetShadowOffset(1,-1)
title:SetText(string.char(124,99,102,102,102,102,100,52,53,99,233,169,172,229,176,143,230,133,167,230,139,141,229,141,150,232,161,140,231,139,153,229,135,187,230,158,170,124,114,32,32,124,99,102,102,100,56,99,48,56,97,86,88,58,115,104,111,119,45,122,107,51,49,48,124,114))

local divider=panel:CreateTexture(nil,string.char(65,82,84,87,79,82,75))
divider:SetColorTexture(0.72,0.53,0.20,0.65)
divider:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),15,-61)
divider:SetPoint(string.char(84,79,80,82,73,71,72,84),panel,string.char(84,79,80,82,73,71,72,84),-15,-61)
divider:SetHeight(1)

-- 物品名称使用独立的深色边框框体，和金币/银币/铜币输入框严格同排。
local priceItemBox=CreateFrame(string.char(70,114,97,109,101),nil,panel)
priceItemBox:SetSize(120,40)
priceItemBox:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),20,-82)
local priceItemBG=priceItemBox:CreateTexture(nil,string.char(66,65,67,75,71,82,79,85,78,68))
priceItemBG:SetAllPoints(priceItemBox)
priceItemBG:SetTexture("Interface\\\\Tooltips\\\\UI-Tooltip-Background")
priceItemBG:SetVertexColor(0.10,0.075,0.025,1)
local priceItemBorder=priceItemBox:CreateTexture(nil,string.char(66,79,82,68,69,82))
priceItemBorder:SetPoint(string.char(84,79,80,76,69,70,84),priceItemBox,string.char(84,79,80,76,69,70,84),0,0)
priceItemBorder:SetPoint(string.char(66,79,84,84,79,77,82,73,71,72,84),priceItemBox,string.char(66,79,84,84,79,77,82,73,71,72,84),0,0)
priceItemBorder:SetTexture("Interface\\\\Tooltips\\\\UI-Tooltip-Border")
priceItemBorder:SetVertexColor(0.78,0.58,0.20,0.9)
local priceItemIcon=priceItemBox:CreateTexture(nil,string.char(65,82,84,87,79,82,75))
priceItemIcon:SetSize(40,40)
priceItemIcon:SetPoint(string.char(76,69,70,84),priceItemBox,string.char(76,69,70,84),5,0)
priceItemIcon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
local priceItemName=priceItemBox:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116,76,97,114,103,101))
priceItemName:SetPoint(string.char(76,69,70,84),priceItemBox,string.char(76,69,70,84),50,0)
priceItemName:SetPoint(string.char(82,73,71,72,84),priceItemBox,string.char(82,73,71,72,84),-4,0)
priceItemName:SetJustifyH(string.char(67,69,78,84,69,82))
priceItemName:SetWordWrap(false)
priceItemName:SetText(string.char(124,99,102,102,100,56,99,50,56,97,229,190,133,230,183,187,229,138,160,231,137,169,229,147,129,124,114))

local function UpdatePriceItemName()
  local id=tonumber(currentSearchItemID)
  local item=id and FindListItem(id) or nil
  if id then
    local name=currentSearchItemName or (item and item.name) or ItemName(id)
    priceItemIcon:SetTexture(ItemIcon(id))
    priceItemName:SetText(string.char(124,99,102,102,102,102,100,52,53,99)..tostring(name)..string.char(124,114))
  else
    item=SelectedItem()
    if item then
      priceItemIcon:SetTexture(ItemIcon(item.itemID))
      priceItemName:SetText(string.char(124,99,102,102,102,102,100,52,53,99)..tostring(item.name or ItemName(item.itemID))..string.char(124,114))
    else
      priceItemIcon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
      priceItemName:SetText(string.char(124,99,102,102,100,56,99,50,56,97,229,190,133,230,183,187,229,138,160,231,137,169,229,147,129,124,114))
    end
  end
end
local function SyncSearchItem()
  local searchText=SearchText()
  if searchText==lastSearchText then return end
  lastSearchText=searchText
  local id=ResolveItemID(searchText)
  currentSearchItemID=id
  currentSearchItemName=NameFromSearchText(searchText,id)
  if id then
    local item=FindListItem(id)
    -- 搜索框切换到清单物品时同步其保存价格；未收录物品则显示 0，不沿用上一个物品的价格。
    DB.selectedItemID=item and id or nil
    if item then SetPriceBoxes(item.gold,item.silver,item.copper)
    else SetPriceBoxes(0,0,0) end
    -- Shift+左键在 Forever 客户端可能只填入纯物品名称，而不是物品链接。
    -- 只要搜索框内容发生变化且能精确解析出物品 ID，就直接调用拍卖行原生搜索栏。
    -- 普通未识别的输入（例如正在输入的半截文字）不会触发搜索。
    local plainName=currentSearchItemName or ItemName(id)
    if state~=string.char(73,68,76,69) then Reset(string.char(230,144,156,231,180,162,231,137,169,229,147,129,229,183,178,229,136,135,230,141,162,239,188,140,230,151,167,231,154,132,231,139,153,229,135,187,230,181,129,231,168,139,229,183,178,233,135,141,231,189,174,227,128,130)) end
    -- 如果输入的是完整物品链接，先规范成纯名称；纯名称则不再重复改写搜索框。
    if searchText and tostring(searchText):match(string.char(124,72,105,116,101,109,58,37,100,43)) then
      SetSearchText(plainName)
      lastSearchText=plainName
    end
    SearchAuctionHouseUI(id,plainName)
  end
  UpdatePriceItemName()
  if RefreshList then RefreshList() end
end

local function MoneyBox(name,label,x,value)
  local e=CreateFrame(string.char(69,100,105,116,66,111,120),name,panel,string.char(73,110,112,117,116,66,111,120,84,101,109,112,108,97,116,101))
  e:SetSize(72,28)
  e:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),x,-88)
  e:SetAutoFocus(false)
  e:SetNumeric(true)
  e:SetMaxLetters(7)
  e:SetFontObject(GameFontHighlightLarge)
  e:SetText(tostring(value or 0))
  e:SetTextInsets(8,8,0,0)
  e:SetScript(string.char(79,110,69,110,116,101,114,80,114,101,115,115,101,100),function(self) self:ClearFocus() end)
  e:SetScript(string.char(79,110,69,115,99,97,112,101,80,114,101,115,115,101,100),function(self) self:ClearFocus() end)

  -- 标签锚定在输入框上方，避免固定坐标造成文字悬空或贴边。
  local l=panel:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116))
  l:SetPoint(string.char(66,79,84,84,79,77,76,69,70,84),e,string.char(84,79,80,76,69,70,84),0,3)
  l:SetWidth(72)
  l:SetJustifyH(string.char(67,69,78,84,69,82))
  l:SetText(label)
  l:SetTextColor(1,0.84,0.42)
end

MoneyBox(string.char(65,72,76,83,95,71,111,108,100,66,111,120),string.char(233,135,145,229,184,129),150,DB.gold or 0)
MoneyBox(string.char(65,72,76,83,95,83,105,108,118,101,114,66,111,120),string.char(233,147,182,229,184,129),240,DB.silver or 0)
MoneyBox(string.char(65,72,76,83,95,67,111,112,112,101,114,66,111,120),string.char(233,147,156,229,184,129),330,DB.copper or 0)

-- 狙击清单：从拍卖行原生商品搜索结果取得 itemID，保存后狙击阶段只使用 ID，不做名称解析或网络查询。
local listTitle=panel:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,78,111,114,109,97,108))
listTitle:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),20,-122)
listTitle:SetText(string.char(231,139,153,229,135,187,230,184,133,229,141,149))
listTitle:SetTextColor(1,0.84,0.42)
searchPreviewText=panel:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116,83,109,97,108,108))
searchPreviewText:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),20,-139)
searchPreviewText:SetText(string.char(124,99,102,102,97,97,97,97,97,97,229,189,147,229,137,141,230,144,156,231,180,162,231,137,169,229,147,129,239,188,154,230,156,170,232,175,134,229,136,171,124,114))
searchPreviewText:SetTextColor(0.78,0.76,0.70)
local listArea=CreateFrame(string.char(83,99,114,111,108,108,70,114,97,109,101),nil,panel,string.char(85,73,80,97,110,101,108,83,99,114,111,108,108,70,114,97,109,101,84,101,109,112,108,97,116,101))
listArea:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),18,-155)
listArea:SetSize(524,177)
local listContent=CreateFrame(string.char(70,114,97,109,101),nil,listArea)
listContent:SetSize(500,177)
listArea:SetScrollChild(listContent)
SetPriceBoxes=function(g,s,c)
  _G.AHLS_GoldBox:SetText(tostring(g or 0)); _G.AHLS_SilverBox:SetText(tostring(s or 0)); _G.AHLS_CopperBox:SetText(tostring(c or 0))
end
RefreshList=function()
  for _,row in ipairs(listRows) do row:Hide(); row:SetParent(nil) end
  wipe(listRows)
  local selectedID=tonumber(DB.selectedItemID)
  UpdatePriceItemName()
  listContent:SetHeight(math.max(177,#DB.items*20))
  for i,item in ipairs(DB.items) do
    local row=CreateFrame(string.char(66,117,116,116,111,110),nil,listContent)
    row:SetSize(500,19); row:SetPoint(string.char(84,79,80,76,69,70,84),listContent,string.char(84,79,80,76,69,70,84),0,-((i-1)*20))
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    local icon=row:CreateTexture(nil,string.char(65,82,84,87,79,82,75))
    icon:SetSize(16,16)
    icon:SetPoint(string.char(76,69,70,84),row,string.char(76,69,70,84),5,0)
    icon:SetTexture(ItemIcon(item.itemID))
    local label=row:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116,83,109,97,108,108))
    label:SetPoint(string.char(76,69,70,84),row,string.char(76,69,70,84),26,0); label:SetJustifyH(string.char(76,69,70,84)); label:SetWidth(474)
    local g,si,c=SplitMoney(PriceCap(item))
    local mark=(selectedID==tonumber(item.itemID)) and string.char(124,99,102,102,51,51,102,102,54,54,91,229,189,147,229,137,141,231,155,174,230,160,135,93,124,114,32) or string.char(124,99,102,102,57,57,57,57,57,57,91,233,128,137,230,139,169,93,124,114,32)
    label:SetText(mark..tostring(item.name or (string.char(231,137,169,229,147,129,73,68,32)..item.itemID))..string.char(32,32,124,99,102,102,102,102,100,52,53,99,230,156,128,233,171,152,32)..g..string.char(233,135,145,32)..si..string.char(233,147,182,32)..c..string.char(233,147,156,124,114))
    row:SetScript(string.char(79,110,67,108,105,99,107),function()
      if tonumber(DB.selectedItemID)==tonumber(item.itemID) then
        DB.selectedItemID=nil
      else
        DB.selectedItemID=tonumber(item.itemID)
        -- 选择清单项目时，同步更新拍卖行搜索框和插件顶部名称/价格。
        currentSearchItemID=tonumber(item.itemID)
        currentSearchItemName=item.name or ItemName(item.itemID)
        local searchValue=currentSearchItemName
        SetSearchText(searchValue)
        lastSearchText=searchValue
        SetPriceBoxes(item.gold,item.silver,item.copper)
      end
      UpdatePriceItemName()
      if state~=string.char(73,68,76,69) then Reset(string.char(231,139,153,229,135,187,231,155,174,230,160,135,229,183,178,229,136,135,230,141,162,239,188,140,229,189,147,229,137,141,230,181,129,231,168,139,229,183,178,229,174,137,229,133,168,233,135,141,231,189,174,227,128,130)) end
      RefreshList()
    end)
    table.insert(listRows,row)
  end
  if searchPreviewText then
    local id=tonumber(currentSearchItemID)
    local item=id and FindListItem(id)
    if id then
      searchPreviewText:SetText(string.char(124,99,102,102,97,97,97,97,97,97,229,189,147,229,137,141,230,144,156,231,180,162,239,188,154)..tostring(currentSearchItemName or (item and item.name) or ItemName(id))..string.char(32,32,124,114)..(item and string.char(124,99,102,102,51,51,102,102,54,54,230,184,133,229,141,149,229,183,178,230,148,182,229,189,149,124,114) or string.char(124,99,102,102,102,102,100,52,53,99,229,176,154,230,156,170,230,148,182,229,189,149,239,188,140,228,187,183,230,160,188,228,184,186,32,48,124,114)))
    else
      searchPreviewText:SetText(string.char(124,99,102,102,97,97,97,97,97,97,229,189,147,229,137,141,230,144,156,231,180,162,231,137,169,229,147,129,239,188,154,230,156,170,232,175,134,229,136,171,239,188,136,232,175,183,32,83,104,105,102,116,43,229,183,166,233,148,174,230,148,190,229,133,165,231,137,169,229,147,129,233,147,190,230,142,165,239,188,137)..string.char(124,114))
    end
  end
end
local setMaximumPrice=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
setMaximumPrice:SetSize(112,28)
setMaximumPrice:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),420,-76)
setMaximumPrice:SetText(string.char(232,174,190,231,189,174,230,156,128,233,171,152,228,187,183,230,160,188))
setMaximumPrice:SetScript(string.char(79,110,67,108,105,99,107),function()
  local searchText=SearchText()
  local id=ResolveItemID(searchText)
  if not id and searchText and searchText:match(string.char(37,83)) then id=tonumber(currentSearchItemID) end
  if not id or id<=0 then Say(string.char(230,151,160,230,179,149,232,175,134,229,136,171,230,144,156,231,180,162,230,161,134,231,137,169,229,147,129,32,73,68,227,128,130,232,175,183,229,133,136,32,83,104,105,102,116,43,229,183,166,233,148,174,231,137,169,229,147,129,239,188,140,232,174,169,230,143,146,228,187,182,232,175,134,229,136,171,231,137,169,229)..string.char(147,129,227,128,130)); return end
  local g=tonumber(_G.AHLS_GoldBox:GetText()) or 0
  local si=tonumber(_G.AHLS_SilverBox:GetText()) or 0
  local copper=tonumber(_G.AHLS_CopperBox:GetText()) or 0
  local item=FindListItem(id)
  if item then
    item.gold,item.silver,item.copper=g,si,copper
    item.name=NameFromSearchText(searchText,id) or item.name or ItemName(id)
    DB.selectedItemID=id
    SaveDB()
    if state~=string.char(73,68,76,69) then Reset(string.char(230,156,128,233,171,152,228,187,183,230,160,188,229,183,178,228,191,174,230,148,185,239,188,140,229,189,147,229,137,141,231,139,153,229,135,187,230,181,129,231,168,139,229,183,178,233,135,141,231,189,174,227,128,130)) end
    RefreshList()
    Say(string.char(229,183,178,232,174,190,231,189,174,32)..item.name..string.char(32,231,154,132,230,156,128,233,171,152,229,141,149,228,187,183,239,188,154)..Money(PriceCap(item))..string.char(227,128,130))
  else
    item={itemID=id,name=NameFromSearchText(searchText,id) or ItemName(id),gold=g,silver=si,copper=copper}
    table.insert(DB.items,item)
    DB.selectedItemID=id
    SaveDB()
    if state~=string.char(73,68,76,69) then Reset(string.char(231,139,153,229,135,187,230,184,133,229,141,149,229,183,178,230,155,180,230,150,176,239,188,140,229,189,147,229,137,141,230,181,129,231,168,139,229,183,178,233,135,141,231,189,174,227,128,130)) end
    RefreshList()
    Say(string.char(229,183,178,230,183,187,229,138,160,32)..item.name..string.char(239,188,140,230,156,128,233,171,152,229,141,149,228,187,183,239,188,154)..Money(PriceCap(item))..string.char(227,128,130))
  end
end)
local deleteItem=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
deleteItem:SetSize(82,27); deleteItem:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),20,-358)
deleteItem:SetText(string.char(229,136,160,233,153,164,233,128,137,228,184,173))
deleteItem:SetScript(string.char(79,110,67,108,105,99,107),function()
  local _,index=SelectedItem()
  if not index then Say(string.char(232,175,183,229,133,136,233,128,137,228,184,173,232,166,129,229,136,160,233,153,164,231,154,132,230,184,133,229,141,149,233,161,185,231,155,174,227,128,130)); return end
  local name=DB.items[index].name or tostring(DB.items[index].itemID)
  table.remove(DB.items,index); DB.selectedItemID=nil
  SaveDB()
  UpdatePriceItemName()
  if state~=string.char(73,68,76,69) then Reset(string.char(230,184,133,229,141,149,233,161,185,231,155,174,229,183,178,229,136,160,233,153,164,239,188,140,229,189,147,229,137,141,230,181,129,231,168,139,229,183,178,233,135,141,231,189,174,227,128,130)) end
  RefreshList(); Say(string.char(229,183,178,228,187,142,231,139,153,229,135,187,230,184,133,229,141,149,229,136,160,233,153,164,239,188,154)..name)
end)
local saveItem=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
saveItem:SetSize(112,27); saveItem:SetPoint(string.char(76,69,70,84),deleteItem,string.char(82,73,71,72,84),8,0)
saveItem:SetText(string.char(228,191,157,229,173,152,233,128,137,228,184,173,228,187,183,230,160,188))
saveItem:SetScript(string.char(79,110,67,108,105,99,107),function()
  local item=SelectedItem()
  if not item then Say(string.char(232,175,183,229,133,136,233,128,137,228,184,173,232,166,129,228,191,174,230,148,185,228,187,183,230,160,188,231,154,132,230,184,133,229,141,149,233,161,185,231,155,174,227,128,130)); return end
  item.gold=tonumber(_G.AHLS_GoldBox:GetText()) or 0
  item.silver=tonumber(_G.AHLS_SilverBox:GetText()) or 0
  item.copper=tonumber(_G.AHLS_CopperBox:GetText()) or 0
  SaveDB()
  RefreshList(); Say(string.char(229,183,178,230,155,180,230,150,176,32)..tostring(item.name)..string.char(32,231,154,132,230,156,128,233,171,152,229,141,149,228,187,183,239,188,154)..Money(PriceCap(item)))
end)

-- 自动搜索模式：插件持续搜索；发现低于最高限价的商品后等待用户右键发起购买。
local function UpdateAutoControls()
  if autoButton then autoButton:SetText(autoSniping and string.char(229,129,156,230,173,162,232,135,170,229,138,168,230,144,156,231,180,162) or string.char(232,135,170,229,138,168,230,144,156,231,180,162)) end
  if intervalButton then intervalButton:SetText(string.format(string.char(233,151,180,233,154,148,239,188,154,37,46,49,102,231,167,146),autoInterval)) end
end
local function StopAutoSniping(message)
  autoSniping=false
  if state==string.char(87,65,73,84,95,82,69,83,85,76,84,83) or state==string.char(82,69,65,68,89) then Reset() end
  UpdateAutoControls()
  if message then Say(message) end
end
local function StartAutoSniping()
  if bruteMode then Say(string.char(232,175,183,229,133,136,229,133,179,233,151,173,230,154,180,229,138,155,230,168,161,229,188,143,239,188,140,229,134,141,229,144,175,229,138,168,232,135,170,229,138,168,230,144,156,231,180,162,227,128,130),string.char(101,114,114,111,114)); return end
  local selected=SelectedItem()
  if not selected then Say(string.char(232,175,183,229,133,136,229,156,168,231,139,153,229,135,187,230,184,133,229,141,149,228,184,173,233,128,137,228,184,173,228,184,128,228,184,170,231,155,174,230,160,135,227,128,130)); return end
  if PriceCap(selected)<=0 then Say(string.char(232,175,183,229,133,136,228,184,186,229,189,147,229,137,141,231,155,174,230,160,135,232,174,190,231,189,174,229,164,167,228,186,142,32,48,32,231,154,132,230,156,128,233,171,152,229,141,149,228,187,183,227,128,130)); return end
  if not ahIsOpen then Say(string.char(232,175,183,229,133,136,230,137,147,229,188,128,230,139,141,229,141,150,232,161,140,227,128,130)); return end
  autoSniping=true
  autoNextScanAt=GetTime()
  UpdateAutoControls()

end
autoButton=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
autoButton:SetSize(112,27)
autoButton:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),390,-358)
autoButton:SetScript(string.char(79,110,67,108,105,99,107),function()
  if autoSniping then StopAutoSniping(string.char(232,135,170,229,138,168,230,144,156,231,180,162,229,183,178,229,129,156,230,173,162,227,128,130)) else StartAutoSniping() end
end)
intervalButton=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
intervalButton:SetSize(105,27)
intervalButton:SetPoint(string.char(76,69,70,84),saveItem,string.char(82,73,71,72,84),12,0)
intervalButton:SetScript(string.char(79,110,67,108,105,99,107),function()
  if autoInterval==0.3 then autoInterval=0.5
  elseif autoInterval==0.5 then autoInterval=1.0
  else autoInterval=0.3 end
  DB.autoInterval=autoInterval
  SaveDB()
  UpdateAutoControls()
  Say(string.char(232,135,170,229,138,168,230,144,156,231,180,162,233,151,180,233,154,148,229,183,178,232,174,190,228,184,186,32)..string.format(string.char(37,46,49,102),autoInterval)..string.char(32,231,167,146,227,128,130))
end)
intervalButton:Show()
UpdateAutoControls()
-- 传统自动模式参数：收割比例与服务器报价容忍比例，均按账号保存。
local function UpdateAutoPurchaseControls()
  if harvestRatioButton then harvestRatioButton:SetText(string.char(230,148,182,229,137,178,230,175,148,228,190,139,239,188,154)..autoHarvestNumerator..string.char(47,52)) end
  if toleranceButton then toleranceButton:SetText(string.char(230,138,165,228,187,183,229,174,185,229,191,141,239,188,154)..autoTolerancePercent..string.char(37)) end
end
harvestRatioButton=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
harvestRatioButton:SetSize(150,27)
harvestRatioButton:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),20,-420)
harvestRatioButton:SetScript(string.char(79,110,67,108,105,99,107),function()
  autoHarvestNumerator=autoHarvestNumerator%4+1
  DB.autoHarvestNumerator=autoHarvestNumerator
  SaveDB()
  UpdateAutoPurchaseControls()
  Say(string.char(228,188,160,231,187,159,232,135,170,229,138,168,230,168,161,229,188,143,230,148,182,229,137,178,230,175,148,228,190,139,229,183,178,232,174,190,228,184,186,32)..autoHarvestNumerator..string.char(47,52,227,128,130))
end)
toleranceButton=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
toleranceButton:SetSize(165,27)
toleranceButton:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),180,-420)
toleranceButton:SetScript(string.char(79,110,67,108,105,99,107),function()
  if autoTolerancePercent==1 then autoTolerancePercent=5
   elseif autoTolerancePercent==5 then autoTolerancePercent=10
   elseif autoTolerancePercent==10 then autoTolerancePercent=15
   elseif autoTolerancePercent==15 then autoTolerancePercent=20
   else autoTolerancePercent=1 end
  DB.autoTolerancePercent=autoTolerancePercent
  SaveDB()
  UpdateAutoPurchaseControls()
  Say(string.char(228,188,160,231,187,159,232,135,170,229,138,168,230,168,161,229,188,143,230,138,165,228,187,183,229,174,185,229,191,141,230,175,148,228,190,139,229,183,178,232,174,190,228,184,186,32)..autoTolerancePercent..string.char(37,239,188,155,229,189,147,229,137,141,230,156,128,233,171,152,233,153,144,228,187,183,231,154,132,229,133,129,232,174,184,228,184,138,233,153,144,228,184,186,32)..Money(TraditionalQuoteLimit(PriceCap(SelectedItem())))..string.char(227,128,130))
end)
UpdateAutoPurchaseControls()
 -- 暴力模式：开启后滚轮上下各触发一次购买请求；关闭时滚轮不绑定、不产生操作。
bruteQuantityButtons={}
local function UpdateBruteControls()
  if bruteModeButton then bruteModeButton:SetText(bruteMode and string.char(230,154,180,229,138,155,230,168,161,229,188,143,239,188,154,229,188,128,229,144,175) or string.char(230,154,180,229,138,155,230,168,161,229,188,143,239,188,154,229,133,179,233,151,173)) end
  if bruteQuantityButton then bruteQuantityButton:SetText(string.char(230,154,180,229,138,155,230,149,176,233,135,143,239,188,154)..bruteQuantity) end
end
bruteModeButton=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
bruteModeButton:SetSize(150,27)
bruteModeButton:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),20,-390)
bruteModeButton:SetScript(string.char(79,110,67,108,105,99,107),function()
  bruteMode=not bruteMode
  if bruteMode then bruteRequestCount=0 end
  DB.bruteMode=bruteMode
  if bruteMode and autoSniping then StopAutoSniping(string.char(229,183,178,229,129,156,230,173,162,232,135,170,229,138,168,230,144,156,231,180,162,239,188,140,230,154,180,229,138,155,230,168,161,229,188,143,229,183,178,229,188,128,229,144,175,227,128,130)) end
  if state~=string.char(73,68,76,69) then Reset(string.char(230,154,180,229,138,155,230,168,161,229,188,143,229,136,135,230,141,162,239,188,140,229,189,147,229,137,141,232,180,173,228,185,176,230,181,129,231,168,139,229,183,178,233,135,141,231,189,174,227,128,130)) end
  SaveDB()
  UpdateBruteControls()
  Bind(ahIsOpen)
  Say(bruteMode and string.char(230,154,180,229,138,155,230,168,161,229,188,143,229,183,178,229,188,128,229,144,175,239,188,154,230,187,154,232,189,174,229,144,145,228,184,138,47,229,144,145,228,184,139,229,157,135,232,167,166,229,143,145,228,184,128,230,172,161,232,180,173,228,185,176,232,175,183,230,177,130,227,128,130) or string.char(230,154,180,229,138,155,230,168,161,229,188,143,229,183,178,229,133,179,233,151,173,239,188,154,230,187,154,232,189,174,230,147,141,228,189,156,230,151,160,230,149,136,239,188,140,229,143,179,233,148,174,230,129,162,229,164,141,230,153,174,233,128,154,231,139,153,229,135,187,230,147,141,228,189,156,227,128,130))
end)
bruteQuantityButton=CreateFrame(string.char(66,117,116,116,111,110),nil,panel,string.char(85,73,80,97,110,101,108,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
bruteQuantityButton:SetSize(165,27)
bruteQuantityButton:SetPoint(string.char(76,69,70,84),bruteModeButton,string.char(82,73,71,72,84),10,0)
bruteQuantityButton:SetScript(string.char(79,110,67,108,105,99,107),function()
  if bruteQuantity==3 then bruteQuantity=5
  elseif bruteQuantity==5 then bruteQuantity=10
  elseif bruteQuantity==10 then bruteQuantity=20
  elseif bruteQuantity==20 then bruteQuantity=50
  elseif bruteQuantity==50 then bruteQuantity=100
  elseif bruteQuantity==100 then bruteQuantity=200
  else bruteQuantity=3 end
  DB.bruteQuantity=bruteQuantity
  SaveDB()
  UpdateBruteControls()
  Say(string.char(230,154,180,229,138,155,230,168,161,229,188,143,229,141,149,230,172,161,232,175,183,230,177,130,230,149,176,233,135,143,229,183,178,232,174,190,228,184,186,32)..bruteQuantity..string.char(227,128,130))
end)
UpdateBruteControls()
bruteModeButton:Hide()
bruteQuantityButton:Hide()
minQuantityCheckbox=CreateFrame(string.char(67,104,101,99,107,66,117,116,116,111,110),string.char(65,72,76,83,95,77,105,110,81,117,97,110,116,105,116,121,67,104,101,99,107,98,111,120),panel,string.char(85,73,67,104,101,99,107,66,117,116,116,111,110,84,101,109,112,108,97,116,101))
minQuantityCheckbox:SetSize(24,24)
minQuantityCheckbox:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),385,-420)
minQuantityCheckbox:SetChecked(DB.autoMinQuantity2)
local minQuantityLabel=minQuantityCheckbox:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116,83,109,97,108,108))
minQuantityLabel:SetPoint(string.char(76,69,70,84),minQuantityCheckbox,string.char(82,73,71,72,84),2,0)
minQuantityLabel:SetText(string.char(229,143,170,232,180,173,228,185,176,230,149,176,233,135,143,32,226,137,165,32,50))
minQuantityCheckbox:SetScript(string.char(79,110,67,108,105,99,107),function(self)
  DB.autoMinQuantity2=self:GetChecked() and true or false
  SaveDB()
  if state==string.char(82,69,65,68,89) and autoSniping then Reset(string.char(232,180,173,228,185,176,230,149,176,233,135,143,230,157,161,228,187,182,229,183,178,228,191,174,230,148,185,239,188,140,233,135,141,230,150,176,230,144,156,231,180,162,229,144,142,231,148,159,230,149,136,227,128,130)) end
  Say(DB.autoMinQuantity2 and string.char(229,183,178,229,188,128,229,144,175,239,188,154,232,135,170,229,138,168,231,139,153,229,135,187,229,191,189,231,149,165,230,149,176,233,135,143,228,184,186,32,49,32,231,154,132,230,140,130,229,141,149,227,128,130) or string.char(229,183,178,229,133,179,233,151,173,239,188,154,232,135,170,229,138,168,231,139,153,229,135,187,228,184,141,229,134,141,233,153,144,229,136,182,230,140,130,229,141,149,230,149,176,233,135,143,227,128,130))
end)
-- 整体音效音量：调节游戏 Sound_SFXVolume，会影响游戏内其他音效；设置按角色保存。
local soundLabel=panel:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116))
soundLabel:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),20,-465)
soundLabel:SetText(string.char(233,159,179,230,149,136,233,159,179,233,135,143))
soundLabel:SetTextColor(1,0.84,0.42)
local soundSlider=CreateFrame(string.char(83,108,105,100,101,114),string.char(65,72,76,83,95,83,111,117,110,100,86,111,108,117,109,101,83,108,105,100,101,114),panel,string.char(79,112,116,105,111,110,115,83,108,105,100,101,114,84,101,109,112,108,97,116,101))
soundSlider:SetPoint(string.char(76,69,70,84),soundLabel,string.char(82,73,71,72,84),12,0)
soundSlider:SetWidth(170)
soundSlider:SetHeight(16)
soundSlider:SetMinMaxValues(0,100)
soundSlider:SetValueStep(1)
if soundSlider.SetObeyStepOnDrag then soundSlider:SetObeyStepOnDrag(true) end
local initialSoundVolume=tonumber(DB.soundVolume)
if not initialSoundVolume and type(GetCVar)==string.char(102,117,110,99,116,105,111,110) then initialSoundVolume=(tonumber(GetCVar(string.char(83,111,117,110,100,95,83,70,88,86,111,108,117,109,101))) or 1)*100 end
initialSoundVolume=math.max(0,math.min(100,initialSoundVolume or 100))
soundSlider:SetValue(initialSoundVolume)
local soundValue=soundSlider:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116,83,109,97,108,108))
soundValue:SetPoint(string.char(76,69,70,84),soundSlider,string.char(82,73,71,72,84),10,0)
soundValue:SetWidth(42)
soundValue:SetJustifyH(string.char(76,69,70,84))
soundValue:SetText(string.format(string.char(37,100,37,37),math.floor(initialSoundVolume+0.5)))
soundSlider:SetScript(string.char(79,110,86,97,108,117,101,67,104,97,110,103,101,100),function(_,value)
  value=math.max(0,math.min(100,tonumber(value) or 100))
  if type(SetCVar)==string.char(102,117,110,99,116,105,111,110) then SetCVar(string.char(83,111,117,110,100,95,83,70,88,86,111,108,117,109,101),tostring(value/100)) end
  DB.soundVolume=math.floor(value+0.5)
  soundValue:SetText(string.format(string.char(37,100,37,37),DB.soundVolume))
  SaveDB()
end)
local bottomDivider=panel:CreateTexture(nil,string.char(65,82,84,87,79,82,75))
bottomDivider:SetColorTexture(0.45,0.35,0.18,0.45)
bottomDivider:SetPoint(string.char(84,79,80,76,69,70,84),panel,string.char(84,79,80,76,69,70,84),15,-495)
bottomDivider:SetPoint(string.char(84,79,80,82,73,71,72,84),panel,string.char(84,79,80,82,73,71,72,84),-15,-495)
bottomDivider:SetHeight(1)

local hint=panel:CreateFontString(nil,string.char(79,86,69,82,76,65,89),string.char(71,97,109,101,70,111,110,116,72,105,103,104,108,105,103,104,116,83,109,97,108,108))
hint:SetPoint(string.char(66,79,84,84,79,77,76,69,70,84),panel,string.char(66,79,84,84,79,77,76,69,70,84),18,12)
hint:SetText(string.char(230,153,174,233,128,154,230,168,161,229,188,143,239,188,154,229,143,179,233,148,174,230,144,156,231,180,162,47,232,180,173,228,185,176,239,188,155,230,154,180,229,138,155,230,168,161,229,188,143,239,188,154,230,187,154,232,189,174,228,184,138,228,184,139,229,144,132,232,167,166,229,143,145,228,184,128,230,172,161,232)..string.char(180,173,228,185,176,232,175,183,230,177,130,239,188,136,229,133,179,233,151,173,230,151,182,230,187,154,232,189,174,230,151,160,230,149,136,239,188,137,227,128,130))
hint:SetTextColor(0.88,0.86,0.80)

-- 从游戏已加载的 SavedVariables 重新绑定运行时数据库，并同步界面。
-- 拍卖行每次打开时自动读取 SavedVariables。
LoadDB=function(showMessage)
  local saved=AHLightningSniperAccountDB
  if type(saved)~=string.char(116,97,98,108,101) then
    Say(string.char(232,142,183,229,143,150,229,164,177,232,180,165,239,188,154,229,133,168,229,177,128,32,83,97,118,101,100,86,97,114,105,97,98,108,101,115,32,65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114,68,66,32,228,184,141,230,152,175,230,156,137,230,149,136,230,149,176,230,141,174,232,161,168,239,188)..string.char(136,229,189,147,229,137,141,231,177,187,229,158,139,239,188,154)..type(saved)..string.char(239,188,137,227,128,130))
    return false
  end
  DB=saved
  if type(DB.items)~=string.char(116,97,98,108,101) then DB.items={} end
  DB.selectedItemID=tonumber(DB.selectedItemID)
  DB.autoMinQuantity2=DB.autoMinQuantity2==true
  local savedHarvest=tonumber(DB.autoHarvestNumerator)
  if savedHarvest and savedHarvest>=1 and savedHarvest<=4 and savedHarvest%1==0 then autoHarvestNumerator=savedHarvest else autoHarvestNumerator=2 end
  local savedTolerance=tonumber(DB.autoTolerancePercent)
  if savedTolerance==1 or savedTolerance==5 or savedTolerance==10 or savedTolerance==15 or savedTolerance==20 then autoTolerancePercent=savedTolerance else autoTolerancePercent=10 end
  UpdateAutoPurchaseControls()
  bruteMode=DB.bruteMode==true
  local savedQty=tonumber(DB.bruteQuantity)
  if savedQty==3 or savedQty==5 or savedQty==10 or savedQty==20 or savedQty==50 or savedQty==100 or savedQty==200 then bruteQuantity=savedQty else bruteQuantity=3 end
  UpdateBruteControls()
  Bind(ahIsOpen)
  local savedInterval=tonumber(DB.autoInterval)
  if savedInterval==0.3 or savedInterval==0.5 or savedInterval==1.0 then autoInterval=savedInterval end
  if minQuantityCheckbox then minQuantityCheckbox:SetChecked(DB.autoMinQuantity2) end
  local selected=SelectedItem()
  if selected then
    currentSearchItemID=tonumber(selected.itemID)
    currentSearchItemName=selected.name or ItemName(selected.itemID)
    SetPriceBoxes(selected.gold,selected.silver,selected.copper)
  else
    currentSearchItemID=nil
    currentSearchItemName=nil
    SetPriceBoxes(0,0,0)
  end
  if state~=string.char(73,68,76,69) then Reset(string.char(229,183,178,233,135,141,230,150,176,232,142,183,229,143,150,230,184,133,229,141,149,239,188,140,229,189,147,229,137,141,231,139,153,229,135,187,230,181,129,231,168,139,229,183,178,233,135,141,231,189,174,227,128,130)) end
  if bruteMode and autoSniping then autoSniping=false; UpdateAutoControls() end
  RefreshList()
  if showMessage then
    Say(string.char(229,183,178,228,187,142,32,83,97,118,101,100,86,97,114,105,97,98,108,101,115,32,233,135,141,230,150,176,232,142,183,229,143,150,230,184,133,229,141,149,239,188,154)..#DB.items..string.char(32,233,161,185,239,188,155,229,189,147,229,137,141,233,128,137,228,184,173,239,188,154)..(selected and tostring(selected.name or selected.itemID) or string.char(230,151,160))..string.char(227,128,130))
  end
  return true
end

local function Anchor()
  -- 面板始终属于 UIParent，是独立窗口；初次打开时停靠在拍卖行右侧，之后可自由拖动。
  if panel.userMoved then return end
  panel:SetParent(UIParent)
  panel:ClearAllPoints()
  local a=_G.AuctionHouseFrame or _G.AuctionFrame
  if a and a:IsShown() then
    panel:SetPoint(string.char(84,79,80,76,69,70,84),a,string.char(84,79,80,82,73,71,72,84),12,0)
  else
    panel:SetPoint(string.char(67,69,78,84,69,82),UIParent,string.char(67,69,78,84,69,82),0,0)
  end
end
panel:SetScript(string.char(79,110,68,114,97,103,83,116,111,112),function(self) self:StopMovingOrSizing(); self.userMoved=true end)
Refresh=function()
  if not HasValidLicense() then ShowActivationUI(); panel:Hide(); Bind(false); return end
  activationFrame:Hide()
  if ahIsOpen then Anchor(); panel:Show(); RefreshList() else panel:Hide(); Bind(false) end
end
local ev={string.char(80,76,65,89,69,82,95,76,79,71,73,78),string.char(80,76,65,89,69,82,95,69,78,84,69,82,73,78,71,95,87,79,82,76,68),string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,83,72,79,87),string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,67,76,79,83,69,68),string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,83,72,79,87,95,69,82,82,79,82),string.char(73,84,69,77,95,83,69,65,82,67,72,95,82,69,83,85,76,84,83,95,85,80,68,65,84,69,68),string.char(67,79,77,77,79,68,73,84,89,95,83,69,65,82,67,72,95,82,69,83,85,76,84,83,95,85,80,68,65,84,69,68),string.char(67,79,77,77,79,68,73,84,89,95,83,69,65,82,67,72,95,82,69,83,85,76,84,83,95,82,69,67,69,73,86,69,68),string.char(67,79,77,77,79,68,73,84,89,95,80,82,73,67,69,95,85,80,68,65,84,69,68),string.char(67,79,77,77,79,68,73,84,89,95,80,82,73,67,69,95,85,78,65,86,65,73,76,65,66,76,69),string.char(67,79,77,77,79,68,73,84,89,95,80,85,82,67,72,65,83,69,68),string.char(67,79,77,77,79,68,73,84,89,95,80,85,82,67,72,65,83,69,95,70,65,73,76,69,68),string.char(67,79,77,77,79,68,73,84,89,95,80,85,82,67,72,65,83,69,95,83,85,67,67,69,69,68,69,68)}
for _,e in ipairs(ev) do ADDON:RegisterEvent(e) end
local licenseCheckPending = true
ADDON:SetScript(string.char(79,110,69,118,101,110,116),function(_,event,...)
  -- 登录/重载后先等待无限服规则集与阵营信息就绪，再进行唯一一次启动授权判断。
  -- 不能在延迟检查前执行旧的即时判断，否则会因 API 暂未就绪而误弹激活窗口。
  if event==string.char(80,76,65,89,69,82,95,76,79,71,73,78) or event==string.char(80,76,65,89,69,82,95,69,78,84,69,82,73,78,71,95,87,79,82,76,68) then
    if licenseCheckPending then
      if C_Timer and type(C_Timer.After)==string.char(102,117,110,99,116,105,111,110) then
        C_Timer.After(2,function()
          licenseCheckPending=false
          if HasValidLicense() then
            activationFrame:Hide()
            if ahIsOpen then Refresh() end
          else
            ShowActivationUI()
            panel:Hide()
            Bind(false)
          end
        end)
      else
        licenseCheckPending=false
        if HasValidLicense() then activationFrame:Hide() else ShowActivationUI() end
      end
    end
    return
  end
  -- 启动授权检查尚未完成时，不让拍卖行事件触发旧的即时授权判断。
  if licenseCheckPending then
    if event==string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,83,72,79,87) then ahIsOpen=true end
    if event==string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,67,76,79,83,69,68) then ahIsOpen=false end
    return
  end
  if not HasValidLicense() then
    if event==string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,83,72,79,87) then ahIsOpen=true end
    if event==string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,67,76,79,83,69,68) then ahIsOpen=false end
    ShowActivationUI()
    panel:Hide()
    Bind(false)
    return
  end
  if event==string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,83,72,79,87) then ahIsOpen=true; LoadDB(false); Refresh(); Say(string.char(231,139,153,229,135,187,230,184,133,229,141,149,229,183,178,229,138,160,232,189,189,239,188,154)..#DB.items..string.char(32,233,161,185,227,128,130))
  elseif event==string.char(65,85,67,84,73,79,78,95,72,79,85,83,69,95,67,76,79,83,69,68) then ahIsOpen=false; autoSniping=false; UpdateAutoControls(); panel:Hide(); Bind(false); Reset()
  elseif event==string.char(73,84,69,77,95,83,69,65,82,67,72,95,82,69,83,85,76,84,83,95,85,80,68,65,84,69,68) then
    local itemKey=...
    local resultItemID=type(itemKey)==string.char(116,97,98,108,101) and tonumber(itemKey.itemID) or nil
    local selected=SelectedItem()
    -- 只处理与当前狙击目标相同的单件搜索事件，其他页面的搜索不能结束本轮狙击。
    if state==string.char(87,65,73,84,95,82,69,83,85,76,84,83) and selected and resultItemID==tonumber(selected.itemID) then
      Reset(string.char(230,144,156,231,180,162,231,187,147,230,158,156,229,177,158,228,186,142,229,141,149,228,187,182,231,137,169,229,147,129,239,188,140,228,184,141,229,177,158,228,186,142,229,189,147,229,137,141,231,137,136,230,156,172,230,148,175,230,140,129,231,154,132,32,67,111,109,109,111,100,105,116,121,32,229,149,134,229,147,129)..string.char(239,188,155,230,156,172,230,172,161,229,143,170,230,148,175,230,140,129,232,141,137,232,141,175,227,128,129,231,159,191,231,159,179,227,128,129,229,184,131,230,150,153,231,173,137,229,143,175,229,160,134,229,143,160,229,149,134,229,147,129,227,128,130))
    end
  elseif event==string.char(67,79,77,77,79,68,73,84,89,95,83,69,65,82,67,72,95,82,69,83,85,76,84,83,95,85,80,68,65,84,69,68) or event==string.char(67,79,77,77,79,68,73,84,89,95,83,69,65,82,67,72,95,82,69,83,85,76,84,83,95,82,69,67,69,73,86,69,68) then
    local id=...
    if id then currentSearchItemID=tonumber(id) end
    -- 只有本插件当前发起的搜索（WAIT_RESULTS）才处理结果，避免接管其他页面的搜索。
    if id and state==string.char(87,65,73,84,95,82,69,83,85,76,84,83) then
      activeItemID=tonumber(id)
      local selected=SelectedItem()
      if selected and tonumber(selected.itemID)==tonumber(id) then
        local minQuantity=(autoSniping and DB.autoMinQuantity2) and 2 or nil
        local cap=PriceCap(selected)
        -- 每一轮只处理本轮返回的搜索结果；不因上一轮报价失败而拦截相同最低价。
        local best,why=Cheapest(id,minQuantity)
        if best and not autoSniping then
          Say(tostring(selected.name or ItemName(id))..string.char(239,189,156,229,189,147,229,137,141,230,156,128,228,189,142,228,187,183,239,188,154)..Money(best.unitPrice)..string.char(47,228,184,170,239,189,156,230,149,176,233,135,143,239,188,154)..tostring(best.quantity))
        elseif not best and not autoSniping then
          Say(tostring(selected.name or ItemName(id))..string.char(239,189,156,229,189,147,229,137,141,230,156,128,228,189,142,228,187,183,239,188,154,230,154,130,230,151,160,230,156,137,230,149,136,230,140,130,229,141,149,239,189,156,230,149,176,233,135,143,239,188,154,48))
        end
        if best and cap>0 and best.unitPrice<cap then
          state,stateStarted=string.char(82,69,65,68,89),GetTime()
          local foundAt=GetTime()
          local visibleQuantity=math.max(1,math.floor(tonumber(best.quantity) or 1))
          local requestQuantity=math.max(1,math.floor(visibleQuantity*autoHarvestNumerator/4))
          candidate={
            itemID=tonumber(id),
            quantity=requestQuantity,
            listedQuantity=visibleQuantity,
            listedUnitPrice=tonumber(best.unitPrice),
            cap=cap,
            itemName=selected.name or ItemName(id),
            foundAt=foundAt,
            searchStartedAt=searchStartedAt,
            searchDuration=math.max(0,foundAt-searchStartedAt),
            searchSequence=searchSequence,
            searchResultEvent=event,
            harvestNumerator=autoHarvestNumerator,
            tolerancePercent=autoTolerancePercent
          }
          local message
          if autoSniping then
            message=string.char(228,189,142,228,187,183,239,188,154)..tostring(selected.name or ItemName(id))..string.char(32)..Money(best.unitPrice)..string.char(47,228,184,170,239,188,155,228,185,176,32)..requestQuantity..string.char(47)..visibleQuantity..string.char(32,228,184,170,227,128,130,229,143,179,233,148,174,232,180,173,228,185,176,227,128,130)
          else
            message=string.char(229,143,145,231,142,176,231,172,166,229,144,136,230,157,161,228,187,182,231,154,132,228,189,142,228,187,183,239,188,129)..tostring(selected.name or ItemName(id))..string.char(239,188,154,230,156,128,228,189,142,32)..Money(best.unitPrice)..string.char(47,228,184,170,239,188,140,230,144,156,231,180,162,229,143,175,232,167,129,230,149,176,233,135,143,32)..tostring(visibleQuantity)..string.char(239,188,140,230,156,172,230,172,161,232,175,183,230,177,130,32)..tostring(requestQuantity)..string.char(32,228,184,170,239,188,136,230,148,182,229,137,178,32)..autoHarvestNumerator..string.char(47,52,239,188,137,239,188,140,230,156,128,233,171,152,233,153,144,228,187,183,32)..Money(cap)..string.char(239,188,140,230,138,165,228,187,183,229,174,185,229,191,141,228,184,138,233,153,144,32)..Money(TraditionalQuoteLimit(cap))..string.char(239,188,136,43)..autoTolerancePercent..string.char(37,41,227,128,130,232,175,183,231,171,139,229,141,179,229,143,179,233,148,174,232,180,173,228,185,176,227,128,130)
          end
          -- 候选和 READY 状态已先写入；提醒优先播放声音，再显示屏幕警告，最后发送聊天文字。
          if PlaySound then
            local sound=(SOUNDKIT and (SOUNDKIT.RAID_WARNING or SOUNDKIT.ALARM_CLOCK_WARNING_3)) or 8959
            pcall(PlaySound,sound,string.char(83,70,88))
          end
          if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo.RAID_WARNING then
            pcall(RaidNotice_AddMessage,RaidWarningFrame,message,ChatTypeInfo.RAID_WARNING)
          end
          Say(message)
        else
          local reason
          if best then
            reason=string.char(230,156,128,228,189,142,229,141,149,228,187,183,32)..Money(best.unitPrice)..string.char(32,228,184,141,228,189,142,228,186,142,230,156,128,233,171,152,233,153,144,228,187,183,32)..Money(cap)..string.char(239,188,155,230,178,161,230,156,137,231,172,166,229,144,136,230,157,161,228,187,182,231,154,132,228,189,142,228,187,183,229,149,134,229,147,129,239,188,140,228,184,139,228,184,128,230,172,161,229,143,179,233,148,174,231,187,167,231,187,173,230,144,156,231,180,162,227,128,130)
          else
            reason=(why or string.char(230,178,161,230,156,137,230,156,137,230,149,136,230,140,130,229,141,149))..string.char(239,188,155,230,178,161,230,156,137,231,172,166,229,144,136,230,157,161,228,187,182,231,154,132,228,189,142,228,187,183,229,149,134,229,147,129,239,188,140,228,184,139,228,184,128,230,172,161,229,143,179,233,148,174,231,187,167,231,187,173,230,144,156,231,180,162,227,128,130)
          end
          if autoSniping then
            Reset()
          else
            Reset(reason)
          end
        end
      else
        Reset(string.char(232,191,148,229,155,158,231,154,132,230,144,156,231,180,162,231,187,147,230,158,156,228,184,141,230,152,175,229,189,147,229,137,141,233,128,137,228,184,173,231,154,132,231,139,153,229,135,187,231,155,174,230,160,135,239,188,140,230,156,172,230,172,161,228,184,141,232,180,173,228,185,176,227,128,130))
      end
    end
  elseif event==string.char(67,79,77,77,79,68,73,84,89,95,80,82,73,67,69,95,85,80,68,65,84,69,68) then
    if state~=string.char(66,85,89,73,78,71) or not candidate then return end
    local unit,total=...
    unit,total=tonumber(unit),tonumber(total)
    if not unit or not total then RefreshAfterPurchaseFailure(candidate.itemID,string.char(230,138,165,228,187,183,230,151,160,230,149,136)); return end
    local quoteDelay=math.max(0,GetTime()-(tonumber(candidate.buyStartedAt) or GetTime()))
    quote={unitPrice=unit,totalPrice=total,responseTime=quoteDelay}
    local old=candidate
    local quoteLimit=old.brute and tonumber(old.cap) or TraditionalQuoteLimit(old.cap,old.tolerancePercent)
    local totalLimit=quoteLimit*old.quantity
    if unit>quoteLimit or total>totalLimit then
      if C_AuctionHouse.CancelCommoditiesPurchase then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
      local msg
      if old.brute then
        msg=string.char(230,138,165,228,187,183,232,182,133,233,153,144)
      else
        local searchedPrice=tonumber(old.listedUnitPrice) or 0
        local searchDelay=tonumber(old.searchDuration) or 0
        if autoSniping then
          msg=string.char(230,138,165,228,187,183,229,164,177,232,180,165,239,188,154,230,156,141,229,138,161,229,153,168,32)..Money(unit)..string.char(47,228,184,170,239,188,155,230,144,156,231,180,162,32)..string.format(string.char(37,46,50,102),searchDelay)..string.char(32,231,167,146,239,188,140,232,180,173,228,185,176,32)..string.format(string.char(37,46,50,102),quoteDelay)..string.char(32,231,167,146,227,128,130,229,183,178,229,143,150,230,182,136,239,188,140,231,187,167,231,187,173,230,144,156,231,180,162,227,128,130)
        else
          msg=string.char(230,138,165,228,187,183,232,182,133,233,153,144,239,188,154,230,144,156,231,180,162,230,156,128,228,189,142,32)..Money(searchedPrice)..string.char(47,228,184,170,239,188,140,230,156,141,229,138,161,229,153,168,230,138,165,228,187,183,32)..Money(unit)..string.char(47,228,184,170,239,188,155,230,156,172,230,172,161,229,183,178,229,143,150,230,182,136,229,185,182,231,171,139,229,141,179,233,135,141,230,144,156,227,128,130)
        end
      end
      RefreshAfterPurchaseFailure(old.itemID,msg)
      return
    end
    state,stateStarted=string.char(67,79,78,70,73,82,77,73,78,71),GetTime()
    local failedItemID=candidate.itemID
    local ok,e=pcall(C_AuctionHouse.ConfirmCommoditiesPurchase,candidate.itemID,candidate.quantity)
    if not ok then RefreshAfterPurchaseFailure(failedItemID,candidate.brute and string.char(231,161,174,232,174,164,229,164,177,232,180,165) or (autoSniping and string.char(231,161,174,232,174,164,229,164,177,232,180,165,239,188,140,231,187,167,231,187,173,230,144,156,231,180,162,227,128,130) or (string.char(231,161,174,232,174,164,232,180,173,228,185,176,229,164,177,232,180,165,239,188,154)..tostring(e)))); return end
    if not autoSniping and not candidate.brute then Say(string.char(230,138,165,228,187,183,231,172,166,229,144,136,228,184,138,233,153,144,239,188,154)..Money(unit)..string.char(47,228,184,170,239,188,140,230,173,163,229,156,168,231,161,174,232,174,164,230,136,144,228,186,164,227,128,130)) end
  elseif event==string.char(67,79,77,77,79,68,73,84,89,95,80,82,73,67,69,95,85,78,65,86,65,73,76,65,66,76,69) then
    if state==string.char(66,85,89,73,78,71) and candidate then
      RefreshAfterPurchaseFailure(candidate.itemID,candidate.brute and string.char(228,187,183,230,160,188,228,184,141,229,143,175,231,148,168) or (autoSniping and nil or string.char(229,149,134,229,147,129,228,187,183,230,160,188,229,183,178,228,184,141,229,143,175,231,148,168,239,188,140,230,151,167,229,128,153,233,128,137,229,183,178,228,189,156,229,186,159,229,185,182,229,136,183,230,150,176,227,128,130)))
    end
  elseif event==string.char(67,79,77,77,79,68,73,84,89,95,80,85,82,67,72,65,83,69,95,83,85,67,67,69,69,68,69,68) then
    -- 此事件无参数；使用当前待确认订单信息立即释放购买状态。
    if candidate and (state==string.char(66,85,89,73,78,71) or state==string.char(67,79,78,70,73,82,77,73,78,71)) then
      local id,qty=candidate.itemID,candidate.quantity
      local unit=quote and quote.unitPrice or candidate.listedUnitPrice
      local total=quote and quote.totalPrice or unit*qty
      Say(string.char(232,180,173,228,185,176,230,136,144,229,138,159,239,188,154)..ItemName(id)..string.char(32,195,151)..qty..string.char(239,188,140,229,141,149,228,187,183,32)..Money(unit)..string.char(239,188,140,230,128,187,228,187,183,32)..Money(total)..string.char(227,128,130),string.char(115,117,99,99,101,115,115))
      Reset()
    end
  elseif event==string.char(67,79,77,77,79,68,73,84,89,95,80,85,82,67,72,65,83,69,68) then
    local id,qty=...
    if candidate and id==candidate.itemID and (state==string.char(66,85,89,73,78,71) or state==string.char(67,79,78,70,73,82,77,73,78,71)) then
      qty=tonumber(qty) or candidate.quantity
      local unit=quote and quote.unitPrice or candidate.listedUnitPrice
      local total=quote and quote.totalPrice or unit*qty
      Say(string.char(232,180,173,228,185,176,230,136,144,229,138,159,239,188,154)..ItemName(id)..string.char(32,195,151)..qty..string.char(239,188,140,229,141,149,228,187,183,32)..Money(unit)..string.char(239,188,140,230,128,187,228,187,183,32)..Money(total)..string.char(227,128,130),string.char(115,117,99,99,101,115,115))
      Reset()
    end
  elseif event==string.char(67,79,77,77,79,68,73,84,89,95,80,85,82,67,72,65,83,69,95,70,65,73,76,69,68) then
    -- 只有正在进行的购买才处理失败事件；READY 阶段的迟到/无关事件不得清掉新候选。
    if candidate and (state==string.char(66,85,89,73,78,71) or state==string.char(67,79,78,70,73,82,77,73,78,71)) then
      RefreshAfterPurchaseFailure(candidate.itemID,candidate.brute and string.char(232,180,173,228,185,176,229,164,177,232,180,165,47,229,183,178,232,162,171,230,138,162,229,133,136,228,185,176,232,181,176) or (autoSniping and nil or string.char(232,180,173,228,185,176,229,164,177,232,180,165,230,136,150,229,149,134,229,147,129,229,183,178,232,162,171,230,138,162,229,133,136,228,185,176,232,181,176,239,188,140,230,151,167,229,128,153,233,128,137,229,183,178,228,189,156,229,186,159,229,185,182,229,136,183,230,150,176,227,128,130)))
    end
  -- AUCTION_HOUSE_SHOW_ERROR 是通用界面事件，不用于重置狙击状态；搜索超时由 OnUpdate 处理。
  end
end)
ADDON:SetScript(string.char(79,110,85,112,100,97,116,101),function(_,elapsed)
  if not HasValidLicense() then Bind(false); return end
  searchPollElapsed=searchPollElapsed+(elapsed or 0)
  if searchPollElapsed>=0.20 then
    searchPollElapsed=0
    if ahIsOpen then SyncSearchItem() end
  end
  local f=GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
  local typing=f and f.IsObjectType and f:IsObjectType(string.char(69,100,105,116,66,111,120))
  Bind(ahIsOpen and not typing)
  if autoSniping and ahIsOpen and state==string.char(73,68,76,69) and GetTime()>=autoNextScanAt then
    local selected=SelectedItem()
    if not selected then
      StopAutoSniping(string.char(232,135,170,229,138,168,230,144,156,231,180,162,229,183,178,229,129,156,230,173,162,239,188,154,229,189,147,229,137,141,230,178,161,230,156,137,233,128,137,228,184,173,231,154,132,231,155,174,230,160,135,227,128,130))
    elseif PriceCap(selected)<=0 then
      StopAutoSniping(string.char(232,135,170,229,138,168,230,144,156,231,180,162,229,183,178,229,129,156,230,173,162,239,188,154,229,189,147,229,137,141,231,155,174,230,160,135,230,156,128,233,171,152,229,141,149,228,187,183,228,184,186,32,48,239,188,140,232,175,183,229,133,136,232,174,190,231,189,174,233,153,144,228,187,183,227,128,130))
    else
      SearchAuctionItem(selected.itemID,true)
    end
  end
  if state==string.char(87,65,73,84,95,82,69,83,85,76,84,83) and stateStarted>0 and GetTime()-stateStarted>4.0 then
    -- 搜索请求等待 4 秒仍无结果时作废本轮，兼容服务器响应稍慢的情况。
    if autoSniping then Reset(nil,nil,true) else Reset(string.char(230,144,156,231,180,162,232,182,133,230,151,182,239,188,140,230,156,172,232,189,174,228,189,156,229,186,159,239,188,140,232,175,183,233,135,141,230,150,176,230,144,156,231,180,162,227,128,130),string.char(101,114,114,111,114),true) end
  elseif state==string.char(82,69,65,68,89) and stateStarted>0 and GetTime()-stateStarted>1.5 then
    -- 候选过期只清除本地缓存，不额外发起搜索；自动模式按原间隔继续扫描。
    if autoSniping then
      Reset()
    else
      Reset(string.char(228,189,142,228,187,183,231,187,147,230,158,156,229,183,178,232,191,135,230,156,159,239,188,136,232,182,133,232,191,135,32,49,46,53,32,231,167,146,239,188,137,239,188,140,232,175,183,233,135,141,230,150,176,230,144,156,231,180,162,227,128,130),string.char(101,114,114,111,114))
    end
  elseif (state==string.char(66,85,89,73,78,71) or state==string.char(67,79,78,70,73,82,77,73,78,71)) and stateStarted>0 and GetTime()-stateStarted>3 then
    if state==string.char(66,85,89,73,78,71) and C_AuctionHouse and C_AuctionHouse.CancelCommoditiesPurchase then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
    local failedItemID=candidate and candidate.itemID
    RefreshAfterPurchaseFailure(failedItemID,candidate and candidate.brute and string.char(229,147,141,229,186,148,232,182,133,230,151,182) or (autoSniping and string.char(230,156,141,229,138,161,229,153,168,229,147,141,229,186,148,232,182,133,230,151,182,239,188,140,231,187,167,231,187,173,230,144,156,231,180,162,227,128,130) or string.char(231,173,137,229,190,133,230,156,141,229,138,161,229,153,168,229,147,141,229,186,148,232,182,133,230,151,182,239,188,140,230,151,167,229,128,153,233,128,137,229,183,178,228,189,156,229,186,159,229,185,182,229,136,183,230,150,176,227,128,130)))
  end
end)
SLASH_AHLS1=string.char(47,97,104,115,110,105,112,101,114)
SlashCmdList.AHLS=function(msg)
  local cmd=(msg or ""):lower():match(string.char(94,37,115,42,40,46,45,41,37,115,42,36))
  if cmd==string.char(115,116,97,116,117,115) or cmd=="" then
    local selected=SelectedItem()
    Say(string.char(230,184,133,229,141,149,233,161,185,231,155,174,239,188,154)..#DB.items..string.char(239,188,155,229,189,147,229,137,141,231,155,174,230,160,135,239,188,154)..(selected and selected.name or string.char(230,151,160))..string.char(239,188,155,230,156,128,233,171,152,229,141,149,228,187,183,239,188,154)..Money(selected and PriceCap(selected) or 0)..string.char(239,188,155,231,138,182,230,128,129,239,188,154)..state); return
  end
  if cmd==string.char(108,105,99,101,110,115,101) then
    local globalDB=AHLightningSniperAccountDB
    local globalLicenses=type(globalDB)==string.char(116,97,98,108,101) and globalDB.licenses or nil
    local licenses=DB.licenses
    local realmType=CurrentRealmType()
    local faction=CurrentFaction()
    local key=realmType and faction and (string.lower(realmType)..string.char(95)..string.lower(faction)) or string.char(230,151,160,230,179,149,231,148,159,230,136,144)
    local license=type(licenses)==string.char(116,97,98,108,101) and licenses[key] or nil
    Say(string.char(230,142,136,230,157,131,232,175,138,230,150,173,239,189,156,230,143,146,228,187,182,231,137,136,230,156,172,239,188,154)..tostring(GetAddOnMetadata and GetAddOnMetadata(string.char(65,72,76,105,103,104,116,110,105,110,103,83,110,105,112,101,114),string.char(86,101,114,115,105,111,110)) or string.char(230,156,170,231,159,165)))
    Say(string.char(230,149,176,230,141,174,229,186,147,229,188,149,231,148,168,228,184,128,232,135,180,239,188,154)..tostring(DB==globalDB)..string.char(239,188,155,229,133,168,229,177,128,230,149,176,230,141,174,229,186,147,231,177,187,229,158,139,239,188,154)..type(globalDB)..string.char(239,188,155,232,191,144,232,161,140,230,149,176,230,141,174,229,186,147,231,177,187,229,158,139,239,188,154)..type(DB))
    Say(string.char(229,189,147,229,137,141,232,167,132,229,136,153,233,155,134,239,188,154)..tostring(realmType)..string.char(239,188,155,229,189,147,229,137,141,233,152,181,232,144,165,239,188,154)..tostring(faction)..string.char(239,188,155,232,174,161,231,174,151,230,142,136,230,157,131,230,167,189,239,188,154)..tostring(key))
    Say(string.char(230,142,136,230,157,131,232,161,168,231,177,187,229,158,139,239,188,154)..type(licenses)..string.char(239,188,155,229,133,168,229,177,128,230,142,136,230,157,131,232,161,168,231,177,187,229,158,139,239,188,154)..type(globalLicenses)..string.char(239,188,155,231,155,174,230,160,135,230,142,136,230,157,131,232,174,176,229,189,149,239,188,154)..type(license))
    if type(license)==string.char(116,97,98,108,101) then
      Say(string.char(232,174,176,229,189,149,229,173,151,230,174,181,239,189,156,116,105,101,114,61)..tostring(license.tier)..string.char(239,188,155,114,101,97,108,109,84,121,112,101,61)..tostring(license.realmType)..string.char(239,188,155,102,97,99,116,105,111,110,61)..tostring(license.faction)..string.char(239,188,155,97,99,116,105,118,97,116,101,100,65,116,61)..tostring(license.activatedAt))
    end
    Say(string.char(230,142,136,230,157,131,229,136,164,230,150,173,231,187,147,230,158,156,239,188,154)..tostring(HasValidLicense())..string.char(239,188,155,229,144,175,229,138,168,230,163,128,230,159,165,231,173,137,229,190,133,228,184,173,239,188,154)..tostring(licenseCheckPending))
    return
  end
  if cmd==string.char(114,101,115,101,116) then Reset(string.char(229,183,178,233,135,141,231,189,174,227,128,130)); return end
  Say(string.char(229,145,189,228,187,164,239,188,154,47,97,104,115,110,105,112,101,114,32,115,116,97,116,117,115,227,128,129,47,97,104,115,110,105,112,101,114,32,114,101,115,101,116,227,128,129,47,97,104,115,110,105,112,101,114,32,108,105,99,101,110,115,101))
end

-- 激活窗口由 PLAYER_LOGIN / PLAYER_ENTERING_WORLD 的延迟授权检查统一控制。
