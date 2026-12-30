local ADDON = CreateFrame("Frame")
local PREFIX = "|cff33ccff[马小慧拍卖狙击]|r "
-- 新版使用账号级 SavedVariables；首次升级时从旧角色级变量迁移数据。
AHLightningSniperAccountDB = AHLightningSniperAccountDB or AHLightningSniperDB or {}
local DB = AHLightningSniperAccountDB
-- 暴力模式默认关闭；用户主动开启后按账号级设置保存。
if DB.bruteMode == nil then DB.bruteMode=false end
if DB.fishingMode == nil then DB.fishingMode=false end
if DB.fishingGold == nil then DB.fishingGold=0 end
if DB.fishingSilver == nil then DB.fishingSilver=1 end
if DB.fishingCopper == nil then DB.fishingCopper=0 end
DB.bruteModeTestBuild=nil

-- 运行期间若其他插件副本/旧加载实例替换了全局 SavedVariables，
-- 每次授权判断和保存前都重新绑定到当前账号级数据库，避免继续读取旧表。
local function SyncAccountDB()
  if type(AHLightningSniperAccountDB) == "table" and AHLightningSniperAccountDB ~= DB then
    DB = AHLightningSniperAccountDB
  elseif type(DB) == "table" and type(AHLightningSniperAccountDB) ~= "table" then
    AHLightningSniperAccountDB = DB
  end
  if type(DB) ~= "table" then
    DB = {}
    AHLightningSniperAccountDB = DB
  end
  return DB
end

-- 恢复用户保存的整体音效音量（0-100）；未设置时不改动游戏原音量。
if tonumber(DB.soundVolume) and type(SetCVar)=="function" then SetCVar("Sound_SFXVolume", tostring(math.max(0, math.min(100, tonumber(DB.soundVolume))) / 100)) end
local state, activeItemID, candidate, quote = "IDLE", nil, nil, nil
local StartTitleAlert, StopTitleAlert
local StartSniperCountdown, StopSniperCountdown
local autoSniping = false
local autoPurchaseCount=0
local bruteMode=DB.bruteMode==true
local fishingMode=DB.fishingMode==true
local fishingGold=math.max(0,math.floor(tonumber(DB.fishingGold) or 0))
local fishingSilver=math.max(0,math.floor(tonumber(DB.fishingSilver) or 0))
local fishingCopper=math.max(0,math.floor(tonumber(DB.fishingCopper) or 0))
local pendingFishingPost=nil
local fishingSearchPaused=false
local purchaseSearchPaused=false
-- 购买失败后的统一清理等待；等待期内禁止搜索和购买。
local cleanupUntil=0
-- 任意搜索请求成功发出后，0.3 秒内禁止再次发起搜索。
local lastSearchSentAt=0
local lastStartSentAt=0
local autoSearchDelayUntil=0
local SEARCH_INTERVAL=0.3
-- 自动搜索最近一次实际发送时间，用于统计真实发送间隔。
local autoSearchLastActualSentAt=nil
-- 暴力模式购买请求的实际发送时间，用于显示本次时间及与上次发送的间隔。
local bruteLastActualSentAt=nil
-- 暴力模式连续 Start/Confirm 统计。
local bruteRun={
  sendQueue={}, sendEventCount=0, lastCallAt=nil, lastSentAt=nil,
  startCount=0, quoteCount=0, unavailableCount=0, pendingStarts=0,
  itemID=nil, quantity=0, confirmCount=0, confirmPending=0,
  purchaseSuccessCount=0, purchaseFailedCount=0, overLimitCount=0,
  cap=0, lastSuccessEventAt=nil
}
local autoSearchSlowCount=0
local autoSearchPauseUntil=0
-- 记录节流系统 Ready=false 持续时间；仅用于诊断，不参与搜索/购买控制。
local throttleReadyWasFalse=false
local throttleReadyFalseAt=nil
local AUTO_SEARCH_SLOW_LIMIT=0.5
local AUTO_SEARCH_SLOW_MAX=3
local AUTO_SEARCH_PAUSE_SECONDS=60
local function IsGlobalCooldownActive()
  return autoSearchPauseUntil>0 and GetTime()<autoSearchPauseUntil
end
local cleanupWasBrute=false
local CLEANUP_DELAY=0.8
local bruteQuantity=tonumber(DB.bruteQuantity) or 3
local autoHarvestNumerator=tonumber(DB.autoHarvestNumerator) or 2
local autoTolerancePercent=tonumber(DB.autoTolerancePercent) or 10
if autoHarvestNumerator<1 or autoHarvestNumerator>4 or autoHarvestNumerator%1~=0 then autoHarvestNumerator=2 end
if autoTolerancePercent~=1 and autoTolerancePercent~=5 and autoTolerancePercent~=10 and autoTolerancePercent~=15 and autoTolerancePercent~=20 then autoTolerancePercent=10 end
if bruteQuantity~=3 and bruteQuantity~=5 and bruteQuantity~=10 and bruteQuantity~=20 and bruteQuantity~=50 and bruteQuantity~=100 and bruteQuantity~=200 then bruteQuantity=3 end
DB.autoMinQuantity2 = DB.autoMinQuantity2 == true
local autoButton, minQuantityCheckbox, bruteModeButton, bruteQuantityButton
local harvestRatioButton, toleranceButton, fishingModeButton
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
local searchSentAt = nil
local lastSearchText = nil
local searchPollElapsed = 0
local searchPreviewText = nil
local listRows = {}
local SetPriceBoxes
local ResolveItemID
local stateStarted, ahIsOpen, bindingActive = 0, false, false
local bindingBruteMode, bindingFishingMode = nil, nil
local bindingOwner = CreateFrame("Frame", "AHLightningSniperBindingOwner", UIParent)
bindingOwner:Show()

local function Say(s,kind)
  if not DEFAULT_CHAT_FRAME then return end
  local message=tostring(s)
  if not kind then
    if message:find("购买成功",1,true) then
      kind="success"
    elseif message:find("失败",1,true) or message:find("错误",1,true)
      or message:find("放弃",1,true) or message:find("超时",1,true)
      or message:find("不可用",1,true) or message:find("未购买",1,true)
      or message:find("无法",1,true) or message:find("无效",1,true) then
      kind="error"
    end
  end
  local color=(kind=="error" and "|cffff3333") or (kind=="success" and "|cffffff00") or "|cffffffff"
  DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. color .. message .. "|r")
end

-- 读取暴雪客户端公开的拍卖行节流系统状态。
local function ReadThrottleReady()
  if type(C_AuctionHouse)~="table"
    or type(C_AuctionHouse.IsThrottledMessageSystemReady)~="function" then
    return nil
  end
  local ok,ready=pcall(C_AuctionHouse.IsThrottledMessageSystemReady)
  if not ok then return nil end
  return ready==true
end

-- 授权系统：第二批激活码统一自生成起 7 天内可使用；成功激活后账号级长期保存。
local LICENSE_EXPIRES_AT = 1801253526 -- 2027-01-29 20:12:06 UTC（第二批激活码延长一个月）
local LICENSE_CODES = {
  -- 第二批：PVP 部落（2 个）
  ["L7RYHRWAK3BP7F9BP2LQ2CA4J5VMFVD3"] = { tier="pvp_horde", realmType="PVP", faction="Horde" },
  ["E53DETY5WCBLFPYT3Q2D6AQMRP65C28B"] = { tier="pvp_horde", realmType="PVP", faction="Horde" },

  -- 第二批：PVP 联盟（2 个）
  ["WBMYUVZZNZLAG93JSCPM5U3K6UKDUDF7"] = { tier="pvp_alliance", realmType="PVP", faction="Alliance" },
  ["6SZTPCR3KWZ5WYWXQB2RNSQP8K9WAE6F"] = { tier="pvp_alliance", realmType="PVP", faction="Alliance" },

  -- 第二批：PVE 部落（2 个）
  ["SSC58QECVBBFH9MMJPBKVT8KDFV6D9DV"] = { tier="pve_horde", realmType="PVE", faction="Horde" },
  ["MEY6YNHUXAFSWAPJXF7FFQCG7VMTKVP5"] = { tier="pve_horde", realmType="PVE", faction="Horde" },

  -- 第二批：PVE 联盟（2 个）
  ["86ZERN4Y88YVSX9NGU3QXRC8UC7FQ897"] = { tier="pve_alliance", realmType="PVE", faction="Alliance" },
  ["BY5A86WJ4UXJ936REC2M3HF3J572384Y"] = { tier="pve_alliance", realmType="PVE", faction="Alliance" },

  -- 第二批：通用（2 个）
  ["GEGQQEFN3VS3CLWZEQ8Q4QC8QKSYWX6K"] = { tier="universal" },
  ["9X9BCVSYHFB283P33N8YJ6EAWGCKTLV3"] = { tier="universal" },
}
-- 无限服规则集识别：实测 PVP=14、PVE=15。
-- 不依赖已被无限服屏蔽的 GetRealmName / GetRealmID。
local function CurrentRealmType()
  local rules = C_GameRules
  if type(rules) ~= "table" or type(rules.GetCurrentGameModeRecordID) ~= "function" then
    return nil
  end
  local ok, recordID = pcall(rules.GetCurrentGameModeRecordID)
  if not ok then return nil end
  recordID = tonumber(recordID)
  if recordID == 14 then return "PVP" end
  if recordID == 15 then return "PVE" end
  return nil
end

-- 无限服实测 UnitFactionGroup 返回 Horde / Alliance。
local function CurrentFaction()
  if type(UnitFactionGroup) ~= "function" then return nil end
  local ok, faction = pcall(UnitFactionGroup, "player")
  if not ok or type(faction) ~= "string" then return nil end
  if faction == "Horde" or faction == "horde" then return "Horde" end
  if faction == "Alliance" or faction == "alliance" then return "Alliance" end
  return nil
end

-- 专用码只在激活时校验当前角色；激活记录保存在账号级数据库，成功后长期有效。
local function LicensePermitsCurrentCharacter(license)
  if type(license) ~= "table" then return false end
  if license.tier == "universal" then return true end
  local faction = CurrentFaction()
  if not faction or type(license.faction) ~= "string"
    or string.lower(faction) ~= string.lower(license.faction) then return false end
  local realmType = CurrentRealmType()
  if not realmType or type(license.realmType) ~= "string"
    or string.upper(realmType) ~= string.upper(license.realmType) then return false end
  return true
end

-- 多环境授权分别保存：PVP部落、PVP联盟、PVE部落、PVE联盟互不覆盖。
-- 兼容旧版本单条 DB.license：首次升级时迁移到对应授权槽位。
DB.licenses = type(DB.licenses) == "table" and DB.licenses or {}
if type(DB.license) == "table" then
  local oldTier = DB.license.tier
  if oldTier == "universal" or oldTier == "pvp_horde" or oldTier == "pvp_alliance"
    or oldTier == "pve_horde" or oldTier == "pve_alliance" then
    if type(DB.licenses[oldTier]) ~= "table" then
      DB.licenses[oldTier] = DB.license
    end
  end
  DB.license = nil
  AHLightningSniperAccountDB = DB
end

local function HasValidLicense()
  SyncAccountDB()
  local licenses = DB.licenses
  if type(licenses) ~= "table" then return false end

  -- 通用授权不限制规则集和阵营。
  local universal = licenses.universal
  if type(universal) == "table" and universal.tier == "universal" then
    return true
  end

  local realmType = CurrentRealmType()
  local faction = CurrentFaction()
  if not realmType or not faction then return false end

  local key = string.lower(realmType) .. "_" .. string.lower(faction)
  local license = licenses[key]
  return type(license) == "table"
    and license.tier == key
    and LicensePermitsCurrentCharacter(license)
end

local activationFrame=CreateFrame("Frame","AHLightningSniperActivationFrame",UIParent)
activationFrame:SetSize(390,190)
activationFrame:SetPoint("CENTER",UIParent,"CENTER",0,0)
activationFrame:SetFrameStrata("DIALOG")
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
local activationTitle=activationFrame:CreateFontString(nil,"OVERLAY","GameFontNormalLarge")
activationTitle:SetPoint("TOP",activationFrame,"TOP",0,-24)
activationTitle:SetText("|cffffd45c马小慧拍卖狙击｜激活|r")
local activationInput=CreateFrame("EditBox","AHLightningSniperActivationInput",activationFrame,"InputBoxTemplate")
activationInput:SetSize(300,32)
activationInput:SetPoint("TOP",activationFrame,"TOP",0,-66)
activationInput:SetAutoFocus(false)
activationInput:SetMaxLetters(40)
activationInput:SetFontObject(GameFontHighlightLarge)
activationInput:SetJustifyH("CENTER")
activationInput:SetTextInsets(8,8,0,0)
local activationButton=CreateFrame("Button",nil,activationFrame,"UIPanelButtonTemplate")
activationButton:SetSize(110,28)
activationButton:SetPoint("TOP",activationInput,"BOTTOM",0,-12)
activationButton:SetText("激活")
local activationStatus=activationFrame:CreateFontString(nil,"OVERLAY","GameFontHighlight")
activationStatus:SetPoint("TOP",activationButton,"BOTTOM",0,-10)
activationStatus:SetWidth(350)
activationStatus:SetJustifyH("CENTER")
activationStatus:SetText("")
local function ShowActivationUI(message)
  -- 激活窗口置于最高界面层，避免与稍后创建的狙击面板重叠。
  activationFrame:SetFrameStrata("FULLSCREEN_DIALOG")
  activationFrame:SetFrameLevel(UIParent:GetFrameLevel()+100)
  activationFrame:Show()
  if message then activationStatus:SetText(message) end
  if _G.AHLightningSniperPanel then _G.AHLightningSniperPanel:Hide() end
end
local function ActivateLicense()
  local code=(activationInput:GetText() or ""):upper():gsub("[%s%-]","")
  local license=LICENSE_CODES[code]
  if not license then
    activationStatus:SetText("|cffff3333激活码错误，请联系马小慧 VX：show-zk310|r")
    return
  end
  if type(time)~="function" or time()>LICENSE_EXPIRES_AT then
    activationStatus:SetText("|cffff3333激活码已过期，请联系VX：show-zk310（马小会）|r")
    return
  end
  if license.tier~="universal" then
    local faction=CurrentFaction()
    if not faction then
      activationStatus:SetText("|cffff3333无法识别当前阵营，请联系VX：show-zk310（马小会）|r")
      return
    end
    if faction~=license.faction then
      activationStatus:SetText("|cffff3333激活码与当前阵营不匹配|r")
      return
    end
    local realmType=CurrentRealmType()
    if not realmType then
      activationStatus:SetText("|cffff3333无法识别当前服务器类型，请联系VX：show-zk310（马小会）|r")
      return
    end
    if realmType~=license.realmType then
      activationStatus:SetText("|cffff3333激活码与当前服务器类型不匹配|r")
      return
    end
  end
  DB.licenses = type(DB.licenses) == "table" and DB.licenses or {}
  -- 只写入当前授权槽位，不覆盖账号内其他规则集/阵营的授权。
  DB.licenses[license.tier]={
    tier=license.tier,
    realmType=license.realmType,
    faction=license.faction,
    activatedAt=type(time)=="function" and time() or 0,
  }
  SaveDB()
  activationStatus:SetText("|cff33ff66激活成功！|r")
  activationFrame:Hide()
  if _G.AuctionHouseFrame and _G.AuctionHouseFrame.IsShown and _G.AuctionHouseFrame:IsShown() then
    ahIsOpen=true
    if LoadDB then LoadDB(false) end
    if Refresh then Refresh() end
  end
end
activationButton:SetScript("OnClick",ActivateLicense)
activationInput:SetScript("OnEnterPressed",function(self) self:ClearFocus(); ActivateLicense() end)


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
  if g>0 then return string.format("%dg %ds %dc",g,s,c) end
  if s>0 then return string.format("%ds %dc",s,c) end
  return string.format("%dc",c)
end
local function ItemName(id)
  if C_Item and C_Item.GetItemNameByID then local n=C_Item.GetItemNameByID(id); if n then return n end end
  if GetItemInfo then local n=GetItemInfo(id); if n then return n end end
  return "物品ID "..tostring(id)
end
-- 从客户端物品缓存读取真实物品图标；缓存尚未就绪时使用问号图标兜底。
local function ItemIcon(id)
  id=tonumber(id)
  if not id then return "Interface\\Icons\\INV_Misc_QuestionMark" end
  local icon
  if C_Item and type(C_Item.GetItemIconByID)=="function" then
    local ok,value=pcall(C_Item.GetItemIconByID,id)
    if ok then icon=value end
  end
  if not icon and type(GetItemIcon)=="function" then
    local ok,value=pcall(GetItemIcon,id)
    if ok then icon=value end
  end
  if not icon and type(GetItemInfo)=="function" then
    local ok,_,_,_,_,_,_,_,_,value=pcall(GetItemInfo,id)
    if ok then icon=value end
  end
  return icon or "Interface\\Icons\\INV_Misc_QuestionMark"
end
local function Reset(msg,kind)
  if StopTitleAlert then StopTitleAlert() end
  if StopSniperCountdown then StopSniperCountdown() end
  state,activeItemID,candidate,quote="IDLE",nil,nil,nil; stateStarted=0
  if msg then Say(msg,kind) end
end
local function SelectedItem()
  local id=tonumber(DB.selectedItemID)
  if not id then return nil end
  return FindListItem(id)
end
local RefreshList
local function Usable(b)
  if not b or type(b.Click)~="function" then return false end
  if b.IsObjectType and not b:IsObjectType("Button") then return false end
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
    if box and type(box.GetText)=="function" and type(box.SetText)=="function" then return box end
  end
end
local function SearchText()
  local box=SearchEditBox()
  if box then
    local ok,value=pcall(box.GetText,box)
    if ok and type(value)=="string" and value:match("%S") then return value end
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
  local id=tonumber(searchText:match("|Hitem:(%d+)"))
  if id then return id end
  -- 不同客户端对 GetItemInfoInstant(name) 的支持不一致，依次尝试名称查询。
  if type(GetItemInfoInstant)=="function" then
    local ok,a=pcall(GetItemInfoInstant,searchText)
    if ok and tonumber(a) then return tonumber(a) end
  end
  if C_Item and type(C_Item.GetItemInfoInstant)=="function" then
    local ok,a=pcall(C_Item.GetItemInfoInstant,searchText)
    if ok and tonumber(a) then return tonumber(a) end
  end
  -- Forever 搜索框可能只接收物品名称。此时从玩家背包反查同名物品的真实 ID。
  local bags=C_Container
  local getSlots=bags and bags.GetContainerNumSlots
  local getID=bags and bags.GetContainerItemID
  local getLink=bags and bags.GetContainerItemLink
  if type(getSlots)~="function" then getSlots=GetContainerNumSlots end
  if type(getID)~="function" then getID=GetContainerItemID end
  if type(getLink)~="function" then getLink=GetContainerItemLink end
  if type(getSlots)=="function" and type(getID)=="function" then
    for bag=0,NUM_BAG_SLOTS or 4 do
      local okSlots,count=pcall(getSlots,bag)
      if okSlots and tonumber(count) then
        for slot=1,count do
          local okID,bagID=pcall(getID,bag,slot)
          bagID=okID and tonumber(bagID) or nil
          if bagID then
            local bagName
            if type(getLink)=="function" then
              local okLink,link=pcall(getLink,bag,slot)
              if okLink and link then bagName=link:match("|h%[(.-)%]|h") end
            end
            if not bagName then bagName=ItemName(bagID) end
            if bagName and bagName==searchText then return bagID end
          end
        end
      end
    end
  end
  -- 最后尝试由缓存物品信息解析名称。
  if type(GetItemInfo)=="function" then
    local ok,name,link=pcall(GetItemInfo,searchText)
    if ok then
      local found=tonumber(link and link:match("|Hitem:(%d+)"))
      if found then return found end
    end
  end
  return nil
end
local function NameFromSearchText(searchText,id)
  local name=searchText and tostring(searchText):match("|h%[(.-)%]|h")
  if name and name~="" then return name end
  return id and ItemName(id) or nil
end
local function Cheapest(id,minQuantity)
  if not C_AuctionHouse or not C_AuctionHouse.GetNumCommoditySearchResults or not C_AuctionHouse.GetCommoditySearchResultInfo then return nil,"当前客户端缺少商品拍卖行查询接口。" end
  local n=C_AuctionHouse.GetNumCommoditySearchResults(id) or 0
  if n<1 then return nil,"当前搜索没有商品结果。" end
  local best
  for i=1,n do
    local info=C_AuctionHouse.GetCommoditySearchResultInfo(id,i)
    if info then
      local unitPrice=tonumber(info.unitPrice)
      local quantity=tonumber(info.quantity)
      if unitPrice and quantity and quantity>0
        and (not minQuantity or quantity>=minQuantity)
        and (not best or unitPrice<best.unitPrice) then
        best={unitPrice=unitPrice,quantity=quantity}
      end
    end
  end
  if not best then return nil,"没有可购买的有效挂单。" end
  return best
end
local function SearchAuctionHouseUI(itemID,itemName)
  local ah=_G.AuctionHouseFrame
  local name=tostring(itemName or ItemName(itemID) or "")
  if not ah or not ah:IsShown() then
    Say("已识别物品，但 AuctionHouseFrame 未显示；无法刷新拍卖行页面。")
    return false
  end
  -- 先切换到购买/浏览页面。部分客户端在其他页签下 SearchBar 虽存在但不可用。
  if ah.SetDisplayMode and AuctionHouseFrameDisplayMode and AuctionHouseFrameDisplayMode.Buy then
    local ok,err=pcall(ah.SetDisplayMode,ah,AuctionHouseFrameDisplayMode.Buy)
    if not ok then Say("切换拍卖行购买页面失败："..tostring(err)); return false end
  end
  local bar=ah.SearchBar
  if not bar then
    Say("拍卖行购买页面没有 SearchBar；当前客户端 UI 结构与预期不同。")
    return false
  end
  -- 优先调用 AuctionHouseFrame 的公开方法，再由搜索栏执行 StartSearch。
  if type(ah.SetSearchText)=="function" then
    local ok,result=pcall(ah.SetSearchText,ah,name)
    if not ok or result==false then
      Say("AuctionHouseFrame:SetSearchText 失败："..tostring(result))
      return false
    end
  elseif type(bar.SetSearchText)=="function" then
    local ok,err=pcall(bar.SetSearchText,bar,name)
    if not ok then Say("SearchBar:SetSearchText 失败："..tostring(err)); return false end
  elseif bar.SearchBox and type(bar.SearchBox.SetText)=="function" then
    bar.SearchBox:SetText(name)
  else
    Say("拍卖行搜索栏没有可用的文字输入控件。")
    return false
  end
  if type(bar.StartSearch)=="function" then
    local ok,err=pcall(bar.StartSearch,bar)
    if not ok then Say("SearchBar:StartSearch 调用失败："..tostring(err)); return false end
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
      if ok then return true end
    end
  end
  Say("搜索文字已填入，但找不到 StartSearch 或可用搜索按钮；未能确认页面刷新。")
  return false
end
local TryAutoSearch
local StopAutoSniping
local function SearchAuctionItem(itemID,forSniping)
  if purchaseSearchPaused or IsGlobalCooldownActive() then return false end
  local now=GetTime()
  if lastSearchSentAt>0 and now-lastSearchSentAt<SEARCH_INTERVAL then return false end
  local api=C_AuctionHouse
  if not api or type(api.SendSearchQuery)~="function" or type(api.MakeItemKey)~="function" then
    Say("当前客户端没有可用的原生拍卖行搜索 API。"); return false
  end
  itemID=tonumber(itemID)
  if not itemID or itemID<=0 then Say("无法搜索：物品 ID 无效。"); return false end
  local okKey,itemKey=pcall(api.MakeItemKey,itemID)
  if not okKey or not itemKey then
    if forSniping then Reset("创建物品搜索键失败："..tostring(itemKey))
    else Say("创建物品搜索键失败："..tostring(itemKey)) end
    return false
  end
  if forSniping then
    searchSequence=searchSequence+1
    searchStartedAt=GetTime()
    searchSentAt=nil
    state,activeItemID,candidate,quote="WAIT_RESULTS",nil,nil,nil
    stateStarted=searchStartedAt
  end
  local ok,err=pcall(api.SendSearchQuery,itemKey,{},false)
  if not ok then
    if forSniping then
      Reset("调用原生搜索 API 失败："..tostring(err))
    else
      Say("调用原生拍卖行搜索失败："..tostring(err))
    end
    return false
  end
  lastSearchSentAt=GetTime()
  -- 不输出每轮自动搜索日志，避免聊天框被高频信息刷屏。
  return true
end
-- 自动狙击只在客户端 Ready 事件后搜索；若事件已在结果返回前到达，则结果处理时补一次状态检查。
TryAutoSearch=function()
  if not autoSniping or not ahIsOpen
    or fishingSearchPaused or purchaseSearchPaused or state~="IDLE"
    or (autoSearchPauseUntil>0 and GetTime()<autoSearchPauseUntil) then return false end
  if ReadThrottleReady()~=true then return false end
  -- Start 请求实际发出后，至少间隔 0.3 秒才允许下一次 Search。
  -- 若间隔尚未结束，记录到期时间，由 OnUpdate 到时补发，不丢失本轮自动搜索。
  local now=GetTime()
  if lastStartSentAt>0 and now-lastStartSentAt<SEARCH_INTERVAL then
    autoSearchDelayUntil=lastStartSentAt+SEARCH_INTERVAL
    return false
  end
  autoSearchDelayUntil=0
  local selected=SelectedItem()
  if not selected then
    StopAutoSniping("自动搜索已停止：当前没有选中的目标。")
    return false
  end
  if PriceCap(selected)<=0 then
    StopAutoSniping("自动搜索已停止：当前目标最高单价为 0，请先设置限价。")
    return false
  end
  return SearchAuctionItem(selected.itemID,true)
end
-- 只统计插件可控制的阶段；实际发送后到报价/成交属于服务器处理，不纳入耗时。
local function PurchaseTimingText(c,finishedAt)
  if type(c)~="table" then return "" end
  local function elapsed(a,b)
    if tonumber(a) and tonumber(b) then return math.max(0,b-a) end
    return nil
  end
  local searchAt=tonumber(c.searchSentAt) or tonumber(c.searchStartedAt)
  local foundAt=tonumber(c.foundAt)
  local clickAt=tonumber(c.rightClickAt)
  local startAt=tonumber(c.startCallAt) or tonumber(c.buyStartedAt)
  local sentAt=tonumber(c.startSentAt)
  local d1=elapsed(searchAt,foundAt)
  local d2=elapsed(foundAt,clickAt)
  local d3=elapsed(clickAt,startAt)
  local d4=elapsed(startAt,sentAt)
  local total=(d1 and d2 and d3 and d4) and (d1+d2+d3+d4) or nil
  local function show(value)
    return value and string.format("%.2f",value).."秒" or "未记录"
  end
  local sessionInfo=""
  if tonumber(c.autoPurchaseCount) then
    sessionInfo="自动购买第 "..tostring(c.autoPurchaseCount).." 次｜"
  end
  return sessionInfo.."计时｜搜索→发现 "..show(d1)
    .."｜发现→右击 "..show(d2)
    .."｜右击→Start "..show(d3)
    .."｜Start→实际发送 "..show(d4)
    .."｜总耗时 "..show(total)
end

-- 只有客户端明确返回购买失败时才执行清理；报价超限等其他流程不清理。
local function RefreshAfterPurchaseFailure(message,shouldCleanup)
  local wasBrute=candidate and candidate.brute==true
  local timing=candidate and PurchaseTimingText(candidate,GetTime()) or nil
  if shouldCleanup then
    cleanupWasBrute=wasBrute
    state="CLEANING"
    stateStarted=GetTime()
    purchaseSearchPaused=true
    cleanupUntil=stateStarted+CLEANUP_DELAY
    candidate=nil
    quote=nil
    activeItemID=nil

    local cancelFn=C_AuctionHouse and C_AuctionHouse.CancelCommoditiesPurchase
    if type(cancelFn)=="function" then
      local ok,err=pcall(cancelFn)
      if not ok then Say("购买失败清理调用异常："..tostring(err),"error") end
    else
      Say("购买失败清理失败：客户端没有 CancelCommoditiesPurchase 接口。","error")
    end
    Say("购买失败，其他人手速更快被抢走了！","error")
    if timing then Say(timing,"error") end
    return
  end

  purchaseSearchPaused=false
  if wasBrute then
    state,activeItemID,candidate,quote="BRUTE_READY",nil,nil,nil
    stateStarted=0
    if message then Say(message,"error") end
    if autoSniping then
      state="IDLE"
      TryAutoSearch()
    end
  else
    Reset(message,"error")
  end
end
local function Buy(selected)
  if IsGlobalCooldownActive() then return end
  if not selected then Reset("当前没有选中的狙击目标。","error"); return end
  if not candidate or state~="READY" then
    Reset("当前没有可用的低价候选，请等待自动搜索或重新投饵。","error")
    return
  end
  if tonumber(candidate.itemID)~=tonumber(selected.itemID)
    or tonumber(activeItemID)~=tonumber(selected.itemID)
    or tonumber(candidate.searchSequence)~=tonumber(searchSequence) then
    Reset("当前低价候选不是选中目标，已放弃购买。","error")
    return
  end
  -- 使用搜索结果返回时记录的挂单，不再二次扫描/重新搜索。
  -- READY 有效期由 OnUpdate 和此处双重保护，防止按键恰好落在过期边界。
  if GetTime()-(tonumber(candidate.foundAt) or stateStarted)>1.5 then
    if autoSniping then
      Reset()
    else
      Reset("低价结果已过期（超过 1.5 秒），请等待自动搜索或重新投饵。","error")
    end
    return
  end
  local cap=PriceCap(selected)
  if cap<=0 then Reset("请先为当前清单物品设置大于 0 的最高单价。","error"); return end
  if cap~=tonumber(candidate.cap) or tonumber(candidate.listedUnitPrice)>=cap then
    Reset("最高限价已变化或候选价格不再符合条件，请等待自动搜索或重新投饵。","error")
    return
  end
  local requestAt=GetTime()
  purchaseSearchPaused=true
  state,stateStarted="BUYING",requestAt
  local requestItemID,requestQuantity=candidate.itemID,candidate.quantity
  if StopTitleAlert then StopTitleAlert() end
  if StopSniperCountdown then StopSniperCountdown() end
  candidate.rightClickAt=requestAt
  candidate.buyStartedAt=GetTime()
  if autoSniping then
    autoPurchaseCount=autoPurchaseCount+1
    candidate.autoPurchaseCount=autoPurchaseCount
  end
  candidate.startCallAt=candidate.buyStartedAt
  candidate.startSentAt=nil
  candidate.quoteAt=nil
  candidate.confirmCallAt=nil
  candidate.confirmSentAt=nil
  -- 先以 Start 调用时刻作为兜底；收到 MESSAGE_SENT 后会校准为实际发送时刻。
  lastStartSentAt=GetTime()
  autoSearchDelayUntil=lastStartSentAt+SEARCH_INTERVAL
  local ok,e=pcall(C_AuctionHouse.StartCommoditiesPurchase,requestItemID,requestQuantity)
  if not ok then
    if autoSniping then
      StopAutoSniping("自动购买请求调用失败，已停止自动狙击："..tostring(e))
    else
      RefreshAfterPurchaseFailure("发起购买报价失败："..tostring(e))
    end
    return
  end
  if not autoSniping then Say("已请求购买 "..ItemName(requestItemID).." ×"..requestQuantity.."，正在核对服务器报价。") end
end
local function StartBrutePurchase(selected)
  if IsGlobalCooldownActive() then return end
  if state=="CLEANING" or state=="FISHING_POST" then Say("清理或上架操作尚未结束。","error"); return end
  if not selected then Say("暴力模式：请先在狙击清单中选中目标。","error"); return end
  local itemID=tonumber(selected.itemID)
  local quantity=math.max(1,math.floor(tonumber(bruteQuantity) or 1))
  local cap=PriceCap(selected)
  if not itemID or cap<=0 then Say("暴力模式：商品无效或最高单价未设置，已阻止购买。","error"); return end
  if not C_AuctionHouse or type(C_AuctionHouse.StartCommoditiesPurchase)~="function" then
    Say("当前客户端没有可用的商品购买接口。","error"); return
  end
  if bruteRun.pendingStarts>0 or bruteRun.confirmPending>0 then
    if bruteRun.itemID~=itemID or bruteRun.quantity~=quantity or bruteRun.cap~=cap then
      Say("暴力模式：上一组请求尚未结束，不能更换商品、数量或限价。","error"); return
    end
  else
    if (state=="BUYING" or state=="CONFIRMING") and not (candidate and candidate.brute) then
      Say("上一笔非暴力购买仍在处理中。","error"); return
    end
    bruteRun.itemID=itemID; bruteRun.quantity=quantity; bruteRun.cap=cap
    bruteRun.lastCallAt=nil; bruteRun.lastSentAt=nil; bruteRun.sendQueue={}
    bruteRun.startCount=0; bruteRun.quoteCount=0; bruteRun.unavailableCount=0
    bruteRun.confirmCount=0; bruteRun.purchaseSuccessCount=0
    bruteRun.purchaseFailedCount=0; bruteRun.overLimitCount=0
    bruteRun.lastSuccessEventAt=nil
    searchSequence=searchSequence+1
    activeItemID=itemID
    candidate={itemID=itemID,quantity=quantity,cap=cap,itemName=selected.name or ItemName(itemID),
      listedUnitPrice=0,foundAt=GetTime(),buyStartedAt=GetTime(),searchSequence=searchSequence,brute=true}
    quote=nil; purchaseSearchPaused=true
    state,stateStarted="BUYING",GetTime()
    if StopTitleAlert then StopTitleAlert() end
    if StopSniperCountdown then StopSniperCountdown() end
  end
  local now=GetTime()
  local callGap=bruteRun.lastCallAt and math.max(0,now-bruteRun.lastCallAt) or nil
  local ok,err=pcall(C_AuctionHouse.StartCommoditiesPurchase,itemID,quantity)
  if not ok then
    Say("暴力模式 Start 调用失败｜"..tostring(err),"error")
    if bruteRun.pendingStarts==0 and bruteRun.confirmPending==0 then
      purchaseSearchPaused=false; Reset(); if bruteMode then state="BRUTE_READY" end
    end
    return
  end
  bruteRun.startCount=bruteRun.startCount+1
  bruteRun.pendingStarts=bruteRun.pendingStarts+1
  bruteRun.sendQueue[#bruteRun.sendQueue+1]={kind="Start"}
  bruteRun.lastCallAt=now
  stateStarted=now
  if callGap then Say(string.format("暴力模式｜Start调用间隔 %.3f秒",callGap),"info") end
  Say(string.format("暴力模式｜Start #%d｜待报价 %d",bruteRun.startCount,bruteRun.pendingStarts),"info")
end
local function Hotkey()
  -- 全局异常冷却期间，任何购买入口均停止。
  if IsGlobalCooldownActive() then return end
  -- 无效右击在入口立即结束：不查授权、不扫描清单、不输出消息，也不触发购买请求。
  if bruteMode or not ahIsOpen then return end
  if state~="READY" or type(candidate)~="table" then return end
  if not HasValidLicense() then ShowActivationUI(); return end
  local selected=SelectedItem()
  if not selected then return end
  -- Buy 内部继续执行目标、搜索轮次、有效期和价格等完整二次校验。
  Buy(selected)
end
local key=CreateFrame("Button","AHLightningSniperHotkeyButton",UIParent)
key:SetSize(1,1); key:SetPoint("TOPLEFT",UIParent,"TOPLEFT",-100,100); key:RegisterForClicks("AnyUp"); key:SetScript("OnClick",Hotkey); key:Show()
local function BruteWheelPurchase()
  -- 全局异常冷却期间，滚轮购买也必须停止，且不能先 Reset 当前流程。
  if IsGlobalCooldownActive() then return end
  -- 第一层只做常量/状态过滤；无效滚轮不查授权、不扫描清单、不调用购买 API。
  if not bruteMode or not ahIsOpen then return end
  if autoSniping and (state=="WAIT_RESULTS" or state=="READY") then Reset() end
  if state~="IDLE" and state~="BRUTE_READY" and not (candidate and candidate.brute and (state=="BUYING" or state=="CONFIRMING")) then return end
  if not HasValidLicense() then return end
  local selected=SelectedItem()
  if not selected then return end
  StartBrutePurchase(selected)
end
local wheelKey=CreateFrame("Button","AHLightningSniperWheelButton",UIParent)
wheelKey:SetSize(1,1); wheelKey:SetPoint("TOPLEFT",UIParent,"TOPLEFT",-140,140)
wheelKey:RegisterForClicks("AnyUp")
wheelKey:SetScript("OnClick",function()
  if bruteMode then
    BruteWheelPurchase()
  else
    Hotkey()
  end
end)
wheelKey:Show()


local function FindBagSlot(itemID)
  local bags=C_Container
  local getSlots=bags and bags.GetContainerNumSlots or GetContainerNumSlots
  local getID=bags and bags.GetContainerItemID or GetContainerItemID
  if type(getSlots)~="function" or type(getID)~="function" then return nil end
  for bag=0,(NUM_BAG_SLOTS or 4) do
    local okSlots,count=pcall(getSlots,bag)
    if okSlots and tonumber(count) then
      for slot=1,count do
        local okID,id=pcall(getID,bag,slot)
        if okID and tonumber(id)==tonumber(itemID) then
          return bag,slot
        end
      end
    end
  end
  return nil
end

local function StartFishingPost()
  if not fishingMode or not ahIsOpen or not HasValidLicense() then return end
  if pendingFishingPost or fishingSearchPaused then return end
  if state=="BUYING" or state=="CONFIRMING" then
    Say("当前正在处理购买请求，请稍后再放饵。","error")
    return
  end
  local selected=SelectedItem()
  if not selected then Say("钓鱼模式：请先在狙击清单中选中商品。","error"); return end
  local price=fishingGold*10000+fishingSilver*100+fishingCopper
  if price<=0 then Say("钓鱼模式：请先设置大于 0 的诱饵价格。","error"); return end
  if not C_AuctionHouse or type(C_AuctionHouse.PostCommodity)~="function" then
    Say("当前客户端没有可用的商品上架接口。","error"); return
  end
  if type(ItemLocation)~="table" or type(ItemLocation.CreateFromBagAndSlot)~="function" then
    Say("当前客户端缺少背包物品定位接口。","error"); return
  end
  local bag,slot=FindBagSlot(selected.itemID)
  if bag==nil then
    Say("背包中没有找到 "..tostring(selected.name or ItemName(selected.itemID)).."。","error")
    return
  end
  local okLocation,location=pcall(ItemLocation.CreateFromBagAndSlot,ItemLocation,bag,slot)
  if not okLocation or not location then
    Say("无法读取背包物品位置。","error"); return
  end
  -- 放饵期间锁住狙击状态，避免自动搜索/旧候选与上架请求互相干扰。
  fishingSearchPaused=true
  state,activeItemID,candidate,quote="FISHING_POST",nil,nil,nil
  stateStarted=0
  pendingFishingPost={
    itemID=tonumber(selected.itemID),
    itemName=selected.name or ItemName(selected.itemID),
    price=price,
    startedAt=GetTime()
  }
  local postInfo=pendingFishingPost
  -- 48 小时；固定上架 1 个。若服务器要求确认，在同一次空格硬件事件中直接确认，不弹窗。
  local ok,needsConfirmation=pcall(C_AuctionHouse.PostCommodity,location,3,1,price)
  if not ok then
    pendingFishingPost=nil
    fishingSearchPaused=false
    state="IDLE"
    Say("放饵上架请求失败："..tostring(needsConfirmation),"error")
    return
  end
  if needsConfirmation and type(C_AuctionHouse.ConfirmPostCommodity)=="function" then
    local confirmOK,confirmError=pcall(C_AuctionHouse.ConfirmPostCommodity,location,3,1,price)
    if not confirmOK then
      pendingFishingPost=nil
      fishingSearchPaused=false
      state="IDLE"
      Say("放饵确认失败："..tostring(confirmError),"error")
      return
    end
  elseif needsConfirmation then
    pendingFishingPost=nil
    fishingSearchPaused=false
    state="IDLE"
    Say("服务器要求二次确认，但当前客户端没有确认接口。","error")
    return
  end
  if pendingFishingPost==postInfo then
    Say("已提交放饵："..postInfo.itemName.." ×1，单价 "..Money(price).."，等待服务器确认。")
  end
end

local fishingKeyButton=CreateFrame("Button","AHLightningSniperFishingButton",UIParent)
fishingKeyButton:SetSize(1,1); fishingKeyButton:SetPoint("TOPLEFT",UIParent,"TOPLEFT",-130,130)
fishingKeyButton:RegisterForClicks("AnyUp"); fishingKeyButton:SetScript("OnClick",StartFishingPost); fishingKeyButton:Show()

local function Bind(on)
  if type(SetOverrideBindingClick)~="function" then return end
  if bindingActive==on and (not on or (bindingBruteMode==bruteMode and bindingFishingMode==fishingMode)) then return end
  if type(ClearOverrideBindings)=="function" then pcall(ClearOverrideBindings,bindingOwner) end
  bindingActive=false
  bindingBruteMode=nil
  bindingFishingMode=nil
  if on then
    bindingOwner:Show()
    local ok,err
    -- 普通模式保留右键；两种模式都将滚轮上下键全局绑定到快速过滤入口。
    if bruteMode then
      ok=true
    else
      ok,err=pcall(SetOverrideBindingClick,bindingOwner,true,"BUTTON2","AHLightningSniperHotkeyButton","RightButton")
      if not ok then Say("鼠标右键绑定失败："..tostring(err)) end
    end
    local wheelUpOK,wheelUpError=pcall(SetOverrideBindingClick,bindingOwner,true,"MOUSEWHEELUP","AHLightningSniperWheelButton","LeftButton")
    local wheelDownOK,wheelDownError=pcall(SetOverrideBindingClick,bindingOwner,true,"MOUSEWHEELDOWN","AHLightningSniperWheelButton","LeftButton")
    if not wheelUpOK then Say("鼠标滚轮上绑定失败："..tostring(wheelUpError)) end
    if not wheelDownOK then Say("鼠标滚轮下绑定失败："..tostring(wheelDownError)) end
    ok=ok and wheelUpOK and wheelDownOK
    if fishingMode then
      local fishOK,fishError=pcall(SetOverrideBindingClick,bindingOwner,true,"SPACE","AHLightningSniperFishingButton","LeftButton")
      if not fishOK then Say("钓鱼模式空格绑定失败："..tostring(fishError)) end
      ok=ok and fishOK
    end
    bindingActive=ok and true or false
    bindingBruteMode=bruteMode
    bindingFishingMode=fishingMode
  end
end


local panel=CreateFrame("Frame","AHLightningSniperPanel",UIParent)
panel:SetSize(560,620)
panel:SetFrameStrata("DIALOG")
panel:SetClampedToScreen(true)
panel:EnableMouse(true)
panel:SetMovable(true)
panel:RegisterForDrag("LeftButton")
panel:SetScript("OnDragStart",function(self) self:StartMoving() end)
panel:Hide()
-- 双重保险：任何代码路径尝试显示狙击主面板时，都必须先通过授权检查。
panel:HookScript("OnShow",function(self)
  if not HasValidLicense() then
    self:Hide()
    Bind(false)
    ShowActivationUI()
  end
end)


-- 显式铺满整个面板的底色纹理，避免客户端 SetBackdrop 不生效时只显示标题栏。
local fullPanelBG=panel:CreateTexture(nil,"BACKGROUND")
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
local titleBar=panel:CreateTexture(nil,"BACKGROUND")
titleBar:SetPoint("TOPLEFT",panel,"TOPLEFT",7,-7)
titleBar:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-7,-7)
titleBar:SetHeight(48)
titleBar:SetTexture("Interface\\Tooltips\\UI-Tooltip-Background")
titleBar:SetVertexColor(0.22,0.15,0.045,0.95)

local title=panel:CreateFontString(nil,"OVERLAY","GameFontNormalHuge")
title:SetPoint("CENTER",titleBar,"CENTER",0,0)
title:SetJustifyH("CENTER")
title:SetShadowColor(0,0,0,1)
title:SetShadowOffset(1,-1)
local normalTitleText="|cffffd45c马小慧拍卖行狙击枪|r  |cffd8c08aVX:show-zk310|r"
local redAlertTitleText="|cffffffff马小慧拍卖行狙击枪  发现多个低价商品！|r"
title:SetText(normalTitleText)

-- 不再使用绿色提醒；数量不足 2 个时保持普通标题，多个低价商品仍使用红色提醒。
StopTitleAlert=function()
  titleBar:SetVertexColor(0.22,0.15,0.045,0.95)
  title:SetText(normalTitleText)
end
StartTitleAlert=function(isSingle)
  if isSingle then
    StopTitleAlert()
  else
    titleBar:SetVertexColor(0.95,0.035,0.025,1)
    title:SetText(redAlertTitleText)
  end
end

-- 倒计时固定显示在插件底部；只在符合条件的候选出现时启动 1 秒计时。
local sniperAlert=CreateFrame("Frame","AHLightningSniperCountdownAlert",panel)
sniperAlert:SetSize(520,64)
sniperAlert:SetFrameStrata("DIALOG")
sniperAlert:SetFrameLevel(panel:GetFrameLevel()+20)
sniperAlert:EnableMouse(false)
if sniperAlert.SetBackdrop then
  sniperAlert:SetBackdrop({
    bgFile="Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile="Interface\\Tooltips\\UI-Tooltip-Border",
    tile=true,tileSize=16,edgeSize=16,
    insets={left=4,right=4,top=4,bottom=4}
  })
  sniperAlert:SetBackdropColor(0.008,0.006,0.003,0.97)
  sniperAlert:SetBackdropBorderColor(0.95,0.62,0.12,1)
end
local alertItem=sniperAlert:CreateFontString(nil,"OVERLAY","GameFontHighlightLarge")
alertItem:SetPoint("TOP",sniperAlert,"TOP",0,-6)
alertItem:SetWidth(500)
alertItem:SetWordWrap(false)
alertItem:SetText("|cffaaaaaa等待符合条件的低价商品...|r")
local alertTrack=CreateFrame("Frame",nil,sniperAlert)
alertTrack:SetSize(420,16)
alertTrack:SetPoint("TOP",alertItem,"BOTTOM",0,-7)
local alertTrackBG=alertTrack:CreateTexture(nil,"BACKGROUND")
alertTrackBG:SetAllPoints(alertTrack)
alertTrackBG:SetColorTexture(0.06,0.06,0.06,1)
local alertFill=alertTrack:CreateTexture(nil,"ARTWORK")
alertFill:SetPoint("LEFT",alertTrack,"LEFT",0,0)
alertFill:SetSize(420,16)
alertFill:SetColorTexture(0.05,0.82,0.12,1)
local alertMarker=alertTrack:CreateTexture(nil,"OVERLAY")
alertMarker:SetColorTexture(1,0.78,0.08,1)
alertMarker:SetSize(4,24)
alertMarker:SetPoint("CENTER",alertTrack,"LEFT",294,0)
local alertMarkerText=sniperAlert:CreateFontString(nil,"OVERLAY","GameFontNormal")
alertMarkerText:SetPoint("TOP",alertTrack,"BOTTOM",0,-2)
alertMarkerText:SetText("|cffffd45c标记位置：剩余 0.70 秒|r")
local alertCountdown=sniperAlert:CreateFontString(nil,"OVERLAY","GameFontNormalLarge")
alertCountdown:SetPoint("RIGHT",alertTrack,"RIGHT",-8,0)
alertCountdown:SetText("|cffffffff1.00 秒|r")

StopSniperCountdown=function()
  sniperAlert:SetScript("OnUpdate",nil)
end
StartSniperCountdown=function(itemName)
  local duration=1.0
  local started=GetTime()
  alertItem:SetText("|cffffd45c发现低价：|r|cff33ff66"..tostring(itemName or "低价商品").."|r")
  alertFill:SetWidth(420)
  alertCountdown:SetText("|cffffffff1.00 秒|r")
  sniperAlert:ClearAllPoints()
  sniperAlert:SetPoint("BOTTOM",panel,"BOTTOM",0,26)
  sniperAlert:Show()
  sniperAlert:SetScript("OnUpdate",function(self)
    local remaining=math.max(0,duration-(GetTime()-started))
    alertFill:SetWidth(420*remaining/duration)
    alertCountdown:SetText(string.format("|cffffffff%.2f 秒|r",remaining))
    if remaining<=0 then StopSniperCountdown() end
  end)
end
sniperAlert:Show()

local divider=panel:CreateTexture(nil,"ARTWORK")
divider:SetColorTexture(0.72,0.53,0.20,0.65)
divider:SetPoint("TOPLEFT",panel,"TOPLEFT",15,-61)
divider:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-15,-61)
divider:SetHeight(1)

-- 物品名称使用独立的深色边框框体，和金币/银币/铜币输入框严格同排。
local priceItemBox=CreateFrame("Frame",nil,panel)
priceItemBox:SetSize(120,40)
priceItemBox:SetPoint("TOPLEFT",panel,"TOPLEFT",20,-82)
local priceItemBG=priceItemBox:CreateTexture(nil,"BACKGROUND")
priceItemBG:SetAllPoints(priceItemBox)
priceItemBG:SetTexture("Interface\\\\Tooltips\\\\UI-Tooltip-Background")
priceItemBG:SetVertexColor(0.10,0.075,0.025,1)
local priceItemBorder=priceItemBox:CreateTexture(nil,"BORDER")
priceItemBorder:SetPoint("TOPLEFT",priceItemBox,"TOPLEFT",0,0)
priceItemBorder:SetPoint("BOTTOMRIGHT",priceItemBox,"BOTTOMRIGHT",0,0)
priceItemBorder:SetTexture("Interface\\\\Tooltips\\\\UI-Tooltip-Border")
priceItemBorder:SetVertexColor(0.78,0.58,0.20,0.9)
local priceItemIcon=priceItemBox:CreateTexture(nil,"ARTWORK")
priceItemIcon:SetSize(40,40)
priceItemIcon:SetPoint("LEFT",priceItemBox,"LEFT",5,0)
priceItemIcon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
local priceItemName=priceItemBox:CreateFontString(nil,"OVERLAY","GameFontHighlightLarge")
priceItemName:SetPoint("LEFT",priceItemBox,"LEFT",50,0)
priceItemName:SetPoint("RIGHT",priceItemBox,"RIGHT",-4,0)
priceItemName:SetJustifyH("CENTER")
priceItemName:SetWordWrap(false)
priceItemName:SetText("|cffd8c28a待添加物品|r")

local function UpdatePriceItemName()
  local id=tonumber(currentSearchItemID)
  local item=id and FindListItem(id) or nil
  if id then
    local name=currentSearchItemName or (item and item.name) or ItemName(id)
    priceItemIcon:SetTexture(ItemIcon(id))
    priceItemName:SetText("|cffffd45c"..tostring(name).."|r")
  else
    item=SelectedItem()
    if item then
      priceItemIcon:SetTexture(ItemIcon(item.itemID))
      priceItemName:SetText("|cffffd45c"..tostring(item.name or ItemName(item.itemID)).."|r")
    else
      priceItemIcon:SetTexture("Interface\\Icons\\INV_Misc_QuestionMark")
      priceItemName:SetText("|cffd8c28a待添加物品|r")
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
    if state~="IDLE" then Reset("搜索物品已切换，旧的狙击流程已重置。") end
    -- 如果输入的是完整物品链接，先规范成纯名称；纯名称则不再重复改写搜索框。
    if searchText and tostring(searchText):match("|Hitem:%d+") then
      SetSearchText(plainName)
      lastSearchText=plainName
    end
    SearchAuctionHouseUI(id,plainName)
  end
  UpdatePriceItemName()
  if RefreshList then RefreshList() end
end

local function MoneyBox(name,label,x,value)
  local e=CreateFrame("EditBox",name,panel,"InputBoxTemplate")
  e:SetSize(72,28)
  e:SetPoint("TOPLEFT",panel,"TOPLEFT",x,-88)
  e:SetAutoFocus(false)
  e:SetNumeric(true)
  e:SetMaxLetters(7)
  e:SetFontObject(GameFontHighlightLarge)
  e:SetText(tostring(value or 0))
  e:SetTextInsets(8,8,0,0)
  e:SetScript("OnEnterPressed",function(self) self:ClearFocus() end)
  e:SetScript("OnEscapePressed",function(self) self:ClearFocus() end)

  -- 标签锚定在输入框上方，避免固定坐标造成文字悬空或贴边。
  local l=panel:CreateFontString(nil,"OVERLAY","GameFontHighlight")
  l:SetPoint("BOTTOMLEFT",e,"TOPLEFT",0,3)
  l:SetWidth(72)
  l:SetJustifyH("CENTER")
  l:SetText(label)
  l:SetTextColor(1,0.84,0.42)
end

MoneyBox("AHLS_GoldBox","金币",150,DB.gold or 0)
MoneyBox("AHLS_SilverBox","银币",240,DB.silver or 0)
MoneyBox("AHLS_CopperBox","铜币",330,DB.copper or 0)

-- 狙击清单：从拍卖行原生商品搜索结果取得 itemID，保存后狙击阶段只使用 ID，不做名称解析或网络查询。
local listTitle=panel:CreateFontString(nil,"OVERLAY","GameFontNormal")
listTitle:SetPoint("TOPLEFT",panel,"TOPLEFT",20,-122)
listTitle:SetText("狙击清单")
listTitle:SetTextColor(1,0.84,0.42)
searchPreviewText=panel:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
searchPreviewText:SetPoint("TOPLEFT",panel,"TOPLEFT",20,-139)
searchPreviewText:SetText("|cffaaaaaa当前搜索物品：未识别|r")
searchPreviewText:SetTextColor(0.78,0.76,0.70)

local listArea=CreateFrame("ScrollFrame",nil,panel,"UIPanelScrollFrameTemplate")
listArea:SetPoint("TOPLEFT",panel,"TOPLEFT",18,-155)
listArea:SetSize(524,177)
-- 滚轮购买由 Bind() 的全局 MOUSEWHEELUP / MOUSEWHEELDOWN 覆盖绑定处理，
-- 不再依赖鼠标是否位于插件面板或清单区域。
local listContent=CreateFrame("Frame",nil,listArea)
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
    local row=CreateFrame("Button",nil,listContent)
    row:SetSize(500,19); row:SetPoint("TOPLEFT",listContent,"TOPLEFT",0,-((i-1)*20))
    row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight")
    local icon=row:CreateTexture(nil,"ARTWORK")
    icon:SetSize(16,16)
    icon:SetPoint("LEFT",row,"LEFT",5,0)
    icon:SetTexture(ItemIcon(item.itemID))
    local label=row:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
    label:SetPoint("LEFT",row,"LEFT",26,0); label:SetJustifyH("LEFT"); label:SetWidth(474)
    local g,si,c=SplitMoney(PriceCap(item))
    local mark=(selectedID==tonumber(item.itemID)) and "|cff33ff66[当前目标]|r " or "|cff999999[选择]|r "
    label:SetText(mark..tostring(item.name or ("物品ID "..item.itemID)).."  |cffffd45c最高 "..g.."金 "..si.."银 "..c.."铜|r")
    row:SetScript("OnClick",function()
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
      if state~="IDLE" then Reset("狙击目标已切换，当前流程已安全重置。") end
      RefreshList()
    end)
    table.insert(listRows,row)
  end
  if searchPreviewText then
    local id=tonumber(currentSearchItemID)
    local item=id and FindListItem(id)
    if id then
      searchPreviewText:SetText("|cffaaaaaa当前搜索："..tostring(currentSearchItemName or (item and item.name) or ItemName(id)).."  |r"..(item and "|cff33ff66清单已收录|r" or "|cffffd45c尚未收录，价格为 0|r"))
    else
      searchPreviewText:SetText("|cffaaaaaa当前搜索物品：未识别（请 Shift+左键放入物品链接）|r")
    end
  end
end
local setMaximumPrice=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
setMaximumPrice:SetSize(112,28)
setMaximumPrice:SetPoint("TOPLEFT",panel,"TOPLEFT",420,-76)
setMaximumPrice:SetText("设置最高价格")
setMaximumPrice:SetScript("OnClick",function()
  local searchText=SearchText()
  local id=ResolveItemID(searchText)
  if not id and searchText and searchText:match("%S") then id=tonumber(currentSearchItemID) end
  if not id or id<=0 then Say("无法识别搜索框物品 ID。请先 Shift+左键物品，让插件识别物品。"); return end
  local g=tonumber(_G.AHLS_GoldBox:GetText()) or 0
  local si=tonumber(_G.AHLS_SilverBox:GetText()) or 0
  local copper=tonumber(_G.AHLS_CopperBox:GetText()) or 0
  local item=FindListItem(id)
  if item then
    item.gold,item.silver,item.copper=g,si,copper
    item.name=NameFromSearchText(searchText,id) or item.name or ItemName(id)
    DB.selectedItemID=id
    SaveDB()
    if state~="IDLE" then Reset("最高价格已修改，当前狙击流程已重置。") end
    RefreshList()
    Say("已设置 "..item.name.." 的最高单价："..Money(PriceCap(item)).."。")
  else
    item={itemID=id,name=NameFromSearchText(searchText,id) or ItemName(id),gold=g,silver=si,copper=copper}
    table.insert(DB.items,item)
    DB.selectedItemID=id
    SaveDB()
    if state~="IDLE" then Reset("狙击清单已更新，当前流程已重置。") end
    RefreshList()
    Say("已添加 "..item.name.."，最高单价："..Money(PriceCap(item)).."。")
  end
end)
local deleteItem=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
deleteItem:SetSize(82,27); deleteItem:SetPoint("TOPLEFT",panel,"TOPLEFT",20,-358)
deleteItem:SetText("删除选中")
deleteItem:SetScript("OnClick",function()
  local _,index=SelectedItem()
  if not index then Say("请先选中要删除的清单项目。"); return end
  local name=DB.items[index].name or tostring(DB.items[index].itemID)
  table.remove(DB.items,index); DB.selectedItemID=nil
  SaveDB()
  UpdatePriceItemName()
  if state~="IDLE" then Reset("清单项目已删除，当前流程已重置。") end
  RefreshList(); Say("已从狙击清单删除："..name)
end)
local saveItem=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
saveItem:SetSize(112,27); saveItem:SetPoint("LEFT",deleteItem,"RIGHT",8,0)
saveItem:SetText("保存选中价格")
saveItem:SetScript("OnClick",function()
  local item=SelectedItem()
  if not item then Say("请先选中要修改价格的清单项目。"); return end
  item.gold=tonumber(_G.AHLS_GoldBox:GetText()) or 0
  item.silver=tonumber(_G.AHLS_SilverBox:GetText()) or 0
  item.copper=tonumber(_G.AHLS_CopperBox:GetText()) or 0
  SaveDB()
  RefreshList(); Say("已更新 "..tostring(item.name).." 的最高单价："..Money(PriceCap(item)))
end)

-- 自动狙击模式：只在客户端 Ready 恢复事件后搜索，发现符合条件的低价后立即发起 Start。
local function UpdateAutoControls()
  if autoButton then
    if IsGlobalCooldownActive() then
      autoButton:SetText("全局冷却 "..math.max(0,math.ceil(autoSearchPauseUntil-GetTime())).."秒")
    else
      autoButton:SetText(autoSniping and "停止自动搜索" or "自动搜索")
    end
  end
end
-- 搜索异常统计不依赖自动狙击开关：凡是本插件发起的狙击搜索都纳入全局检测。
local function RegisterSlowSearch(duration,now)
  autoSearchSlowCount=autoSearchSlowCount+1
  Reset()
  Say(string.format("搜索耗时 %.3f 秒，超过 0.5 秒，本轮结果作废（连续异常 %d/%d）。",duration,autoSearchSlowCount,AUTO_SEARCH_SLOW_MAX),"warning")
  if autoSearchSlowCount>=AUTO_SEARCH_SLOW_MAX then
    autoSearchPauseUntil=(now or GetTime())+AUTO_SEARCH_PAUSE_SECONDS
    autoSearchDelayUntil=0
    UpdateAutoControls()
    Say("连续 3 次搜索耗时超过 0.5 秒，插件进入全局 60 秒冷却：查询和购买全部暂停。","warning")
    return true
  end
  if autoSniping then TryAutoSearch() end
  return false
end
StopAutoSniping=function(message)
  autoSniping=false
  if state=="WAIT_RESULTS" or state=="READY" then Reset() end
  UpdateAutoControls()
  if message then Say(message) end
end
local function StartAutoSniping()
  if IsGlobalCooldownActive() then
    Say("插件处于全局异常冷却中，暂不可查询或购买。","warning")
    return
  end
  local selected=SelectedItem()
  if not selected then Say("请先在狙击清单中选中一个目标。"); return end
  if PriceCap(selected)<=0 then Say("请先为当前目标设置大于 0 的最高单价。"); return end
  if not ahIsOpen then Say("请先打开拍卖行。"); return end
  autoSniping=true
  autoSearchLastActualSentAt=nil
  -- 连续慢搜索计数和全局冷却由全局检测器管理，启动自动搜索不得擅自清零。
  autoPurchaseCount=0
  UpdateAutoControls()
  if not TryAutoSearch() then
    Say("自动搜索已启动｜等待客户端 Ready 恢复事件。","info")
  end
end
autoButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
autoButton:SetSize(165,27)
autoButton:SetPoint("TOPLEFT",panel,"TOPLEFT",390,-358)
autoButton:SetScript("OnClick",function()
  if autoSniping then StopAutoSniping("自动搜索已停止。") else StartAutoSniping() end
end)
UpdateAutoControls()
-- 传统自动模式参数：收割比例与服务器报价容忍比例，均按账号保存。
local function UpdateAutoPurchaseControls()
  if harvestRatioButton then harvestRatioButton:SetText("收割比例："..autoHarvestNumerator.."/4") end
  if toleranceButton then toleranceButton:SetText("报价容忍："..autoTolerancePercent.."%") end
end
harvestRatioButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
harvestRatioButton:SetSize(150,27)
harvestRatioButton:SetPoint("TOPLEFT",panel,"TOPLEFT",20,-420)
harvestRatioButton:SetScript("OnClick",function()
  autoHarvestNumerator=autoHarvestNumerator%4+1
  DB.autoHarvestNumerator=autoHarvestNumerator
  SaveDB()
  UpdateAutoPurchaseControls()
  Say("传统自动模式收割比例已设为 "..autoHarvestNumerator.."/4。")
end)
toleranceButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
toleranceButton:SetSize(165,27)
toleranceButton:SetPoint("TOPLEFT",panel,"TOPLEFT",180,-420)
toleranceButton:SetScript("OnClick",function()
  if autoTolerancePercent==1 then autoTolerancePercent=5
   elseif autoTolerancePercent==5 then autoTolerancePercent=10
   elseif autoTolerancePercent==10 then autoTolerancePercent=15
   elseif autoTolerancePercent==15 then autoTolerancePercent=20
   else autoTolerancePercent=1 end
  DB.autoTolerancePercent=autoTolerancePercent
  SaveDB()
  UpdateAutoPurchaseControls()
  Say("传统自动模式报价容忍比例已设为 "..autoTolerancePercent.."%；当前最高限价的允许上限为 "..Money(TraditionalQuoteLimit(PriceCap(SelectedItem()))).."。")
end)
UpdateAutoPurchaseControls()
 -- 暴力模式：开启后滚轮上下各触发一次购买请求；关闭时滚轮不绑定、不产生操作。
local function UpdateBruteControls()
  if bruteModeButton then bruteModeButton:SetText(bruteMode and "暴力模式：开启" or "暴力模式：关闭") end
  if bruteQuantityButton then bruteQuantityButton:SetText("暴力数量："..bruteQuantity) end
end
bruteModeButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
bruteModeButton:SetSize(150,27)
bruteModeButton:SetPoint("TOPLEFT",panel,"TOPLEFT",20,-390)
bruteModeButton:SetScript("OnClick",function()
  bruteMode=not bruteMode
  DB.bruteMode=bruteMode
  SaveDB()
  UpdateBruteControls()
  Bind(ahIsOpen)
  Say(bruteMode and "暴力模式已开启：滚轮向上/向下均触发一次购买请求。" or "暴力模式已关闭：滚轮操作无效，右键恢复普通狙击操作。")
end)
bruteQuantityButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
bruteQuantityButton:SetSize(165,27)
bruteQuantityButton:SetPoint("LEFT",bruteModeButton,"RIGHT",10,0)
bruteQuantityButton:SetScript("OnClick",function()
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
  Say("暴力模式单次请求数量已设为 "..bruteQuantity.."。")
end)
UpdateBruteControls()

-- 独立盲法按钮已移除；连续 Start/Confirm 已并入暴力模式。
-- 钓鱼模式：所有商品共用一个诱饵单价，固定上架 1 个。
local function UpdateFishingControls()
  if fishingModeButton then fishingModeButton:SetText(fishingMode and "钓鱼模式：开启" or "钓鱼模式：关闭") end
end
fishingModeButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
fishingModeButton:SetSize(150,27)
fishingModeButton:SetPoint("TOPLEFT",panel,"TOPLEFT",20,-450)
fishingModeButton:SetScript("OnClick",function()
  fishingMode=not fishingMode
  DB.fishingMode=fishingMode
  SaveDB()
  UpdateFishingControls()
  Bind(ahIsOpen)
  Say(fishingMode and "钓鱼模式已开启：拍卖行打开时按空格上架当前选中商品。" or "钓鱼模式已关闭：空格恢复正常跳跃。")
end)
local fishingPriceLabel=panel:CreateFontString(nil,"OVERLAY","GameFontHighlight")
fishingPriceLabel:SetText("统一诱饵价")
fishingPriceLabel:SetTextColor(1,0.84,0.42)

local function CreateFishingPriceBox(name,label,x,value,currency)
  local box=CreateFrame("EditBox",name,panel,"InputBoxTemplate")
  box:SetSize(40,23)
  box:SetPoint("TOPLEFT",panel,"TOPLEFT",x,-450)
  box:SetAutoFocus(false)
  box:SetNumeric(true)
  box:SetMaxLetters(7)
  box:SetFontObject(GameFontHighlight)
  box:SetText(tostring(value or 0))
  box:SetTextInsets(4,4,0,0)
  local caption=panel:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
  caption:SetPoint("LEFT",box,"RIGHT",3,0)
  caption:SetText(label)
  local function Commit()
    local n=math.max(0,math.floor(tonumber(box:GetText()) or 0))
    box:SetText(tostring(n))
    if currency=="gold" then fishingGold=n; DB.fishingGold=n
    elseif currency=="silver" then fishingSilver=n; DB.fishingSilver=n
    else fishingCopper=n; DB.fishingCopper=n end
    SaveDB()
  end
  box:SetScript("OnEnterPressed",function(self) Commit(); self:ClearFocus() end)
  box:SetScript("OnEditFocusLost",Commit)
  return box,caption
end
local fishingGoldBox=CreateFishingPriceBox("AHLS_FishingGoldBox","金",180,fishingGold,"gold")
local fishingSilverBox=CreateFishingPriceBox("AHLS_FishingSilverBox","银",250,fishingSilver,"silver")
local fishingCopperBox,fishingCopperCaption=CreateFishingPriceBox("AHLS_FishingCopperBox","铜",320,fishingCopper,"copper")
fishingPriceLabel:SetPoint("LEFT",fishingCopperCaption,"RIGHT",8,0)
UpdateFishingControls()

-- 暴力模式按钮在测试分支中正常显示
-- 暴力模式数量按钮在测试分支中正常显示
minQuantityCheckbox=CreateFrame("CheckButton","AHLS_MinQuantityCheckbox",panel,"UICheckButtonTemplate")
minQuantityCheckbox:SetSize(24,24)
minQuantityCheckbox:SetPoint("TOPLEFT",panel,"TOPLEFT",385,-420)
minQuantityCheckbox:SetChecked(DB.autoMinQuantity2)
local minQuantityLabel=minQuantityCheckbox:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
minQuantityLabel:SetPoint("LEFT",minQuantityCheckbox,"RIGHT",2,0)
minQuantityLabel:SetText("只购买数量 ≥ 2")
minQuantityCheckbox:SetScript("OnClick",function(self)
  DB.autoMinQuantity2=self:GetChecked() and true or false
  SaveDB()
  if state=="READY" and autoSniping then Reset("购买数量条件已修改，重新搜索后生效。") end
  Say(DB.autoMinQuantity2 and "已开启：自动狙击忽略数量为 1 的挂单。" or "已关闭：自动狙击不再限制挂单数量。")
end)
-- 整体音效音量：调节游戏 Sound_SFXVolume，会影响游戏内其他音效；设置按角色保存。
local soundLabel=panel:CreateFontString(nil,"OVERLAY","GameFontHighlight")
soundLabel:SetPoint("TOPLEFT",panel,"TOPLEFT",20,-500)
soundLabel:SetText("音效音量")
soundLabel:SetTextColor(1,0.84,0.42)
local soundSlider=CreateFrame("Slider","AHLS_SoundVolumeSlider",panel,"OptionsSliderTemplate")
soundSlider:SetPoint("LEFT",soundLabel,"RIGHT",12,0)
soundSlider:SetWidth(170)
soundSlider:SetHeight(16)
soundSlider:SetMinMaxValues(0,100)
soundSlider:SetValueStep(1)
if soundSlider.SetObeyStepOnDrag then soundSlider:SetObeyStepOnDrag(true) end
local initialSoundVolume=tonumber(DB.soundVolume)
if not initialSoundVolume and type(GetCVar)=="function" then initialSoundVolume=(tonumber(GetCVar("Sound_SFXVolume")) or 1)*100 end
initialSoundVolume=math.max(0,math.min(100,initialSoundVolume or 100))
soundSlider:SetValue(initialSoundVolume)
local soundValue=soundSlider:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
soundValue:SetPoint("LEFT",soundSlider,"RIGHT",10,0)
soundValue:SetWidth(42)
soundValue:SetJustifyH("LEFT")
soundValue:SetText(string.format("%d%%",math.floor(initialSoundVolume+0.5)))
soundSlider:SetScript("OnValueChanged",function(_,value)
  value=math.max(0,math.min(100,tonumber(value) or 100))
  if type(SetCVar)=="function" then SetCVar("Sound_SFXVolume",tostring(value/100)) end
  DB.soundVolume=math.floor(value+0.5)
  soundValue:SetText(string.format("%d%%",DB.soundVolume))
  SaveDB()
end)
local bottomDivider=panel:CreateTexture(nil,"ARTWORK")
bottomDivider:SetColorTexture(0.45,0.35,0.18,0.45)
bottomDivider:SetPoint("TOPLEFT",panel,"TOPLEFT",15,-535)
bottomDivider:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-15,-535)
bottomDivider:SetHeight(1)

local hint=panel:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
hint:SetPoint("BOTTOMLEFT",panel,"BOTTOMLEFT",18,12)
hint:SetText("普通模式：右键搜索/购买；暴力模式：滚轮购买；钓鱼模式：拍卖行打开时按空格上架 1 个。")
hint:SetTextColor(0.88,0.86,0.80)

-- 从游戏已加载的 SavedVariables 重新绑定运行时数据库，并同步界面。
-- 拍卖行每次打开时自动读取 SavedVariables。
LoadDB=function(showMessage)
  local saved=AHLightningSniperAccountDB
  if type(saved)~="table" then
    Say("获取失败：全局 SavedVariables AHLightningSniperDB 不是有效数据表（当前类型："..type(saved).."）。")
    return false
  end
  DB=saved
  if type(DB.items)~="table" then DB.items={} end
  DB.selectedItemID=tonumber(DB.selectedItemID)
  DB.autoMinQuantity2=DB.autoMinQuantity2==true
  local savedHarvest=tonumber(DB.autoHarvestNumerator)
  if savedHarvest and savedHarvest>=1 and savedHarvest<=4 and savedHarvest%1==0 then autoHarvestNumerator=savedHarvest else autoHarvestNumerator=2 end
  local savedTolerance=tonumber(DB.autoTolerancePercent)
  if savedTolerance==1 or savedTolerance==5 or savedTolerance==10 or savedTolerance==15 or savedTolerance==20 then autoTolerancePercent=savedTolerance else autoTolerancePercent=10 end
  UpdateAutoPurchaseControls()
  bruteMode=DB.bruteMode==true
  fishingMode=DB.fishingMode==true
  fishingGold=math.max(0,math.floor(tonumber(DB.fishingGold) or 0))
  fishingSilver=math.max(0,math.floor(tonumber(DB.fishingSilver) or 0))
  fishingCopper=math.max(0,math.floor(tonumber(DB.fishingCopper) or 0))
  if fishingGoldBox then fishingGoldBox:SetText(tostring(fishingGold)) end
  if fishingSilverBox then fishingSilverBox:SetText(tostring(fishingSilver)) end
  if fishingCopperBox then fishingCopperBox:SetText(tostring(fishingCopper)) end
  UpdateFishingControls()
  local savedQty=tonumber(DB.bruteQuantity)
  if savedQty==3 or savedQty==5 or savedQty==10 or savedQty==20 or savedQty==50 or savedQty==100 or savedQty==200 then bruteQuantity=savedQty else bruteQuantity=3 end
  UpdateBruteControls()
  Bind(ahIsOpen)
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
  if state~="IDLE" then Reset("已重新获取清单，当前狙击流程已重置。") end
  if bruteMode and autoSniping then autoSniping=false; UpdateAutoControls() end
  RefreshList()
  if showMessage then
    Say("已从 SavedVariables 重新获取清单："..#DB.items.." 项；当前选中："..(selected and tostring(selected.name or selected.itemID) or "无").."。")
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
    panel:SetPoint("TOPLEFT",a,"TOPRIGHT",12,0)
  else
    panel:SetPoint("CENTER",UIParent,"CENTER",0,0)
  end
end
panel:SetScript("OnDragStop",function(self) self:StopMovingOrSizing(); self.userMoved=true end)
Refresh=function()
  if not HasValidLicense() then ShowActivationUI(); panel:Hide(); Bind(false); return end
  activationFrame:Hide()
  if ahIsOpen then Anchor(); panel:Show(); RefreshList() else panel:Hide(); Bind(false) end
end
local ev={"PLAYER_LOGIN","PLAYER_ENTERING_WORLD","AUCTION_HOUSE_SHOW","AUCTION_HOUSE_CLOSED","AUCTION_HOUSE_AUCTION_CREATED","AUCTION_MULTISELL_FAILURE","ITEM_SEARCH_RESULTS_UPDATED","COMMODITY_SEARCH_RESULTS_UPDATED","COMMODITY_SEARCH_RESULTS_RECEIVED","COMMODITY_PRICE_UPDATED","COMMODITY_PRICE_UNAVAILABLE","COMMODITY_PURCHASED","COMMODITY_PURCHASE_FAILED","COMMODITY_PURCHASE_SUCCEEDED","AUCTION_HOUSE_THROTTLED_SYSTEM_READY","AUCTION_HOUSE_THROTTLED_MESSAGE_SENT"}
for _,e in ipairs(ev) do
  local ok,err=pcall(ADDON.RegisterEvent,ADDON,e)
  if not ok then
    local msg="事件注册失败："..tostring(e).."｜"..tostring(err)
    if DEFAULT_CHAT_FRAME and type(DEFAULT_CHAT_FRAME.AddMessage)=="function" then
      DEFAULT_CHAT_FRAME:AddMessage("|cffff5555[马小慧拍卖狙击]|r "..msg)
    elseif type(print)=="function" then
      print("[马小慧拍卖狙击] "..msg)
    end
  end
end
local licenseCheckPending = true
ADDON:SetScript("OnEvent",function(_,event,...)
  -- 登录/重载后先等待无限服规则集与阵营信息就绪，再进行唯一一次启动授权判断。
  -- 不能在延迟检查前执行旧的即时判断，否则会因 API 暂未就绪而误弹激活窗口。
  if event=="PLAYER_LOGIN" or event=="PLAYER_ENTERING_WORLD" then
    if licenseCheckPending then
      if C_Timer and type(C_Timer.After)=="function" then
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
    if event=="AUCTION_HOUSE_SHOW" then
      ahIsOpen=true
    end
    if event=="AUCTION_HOUSE_CLOSED" then
      ahIsOpen=false
    end
    return
  end
  if event=="AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
    local sentAt=GetTime()
    if #bruteRun.sendQueue>0 then
      bruteRun.sendEventCount=bruteRun.sendEventCount+1
      local matched=table.remove(bruteRun.sendQueue,1)
      local interval=bruteRun.lastSentAt and math.max(0,sentAt-bruteRun.lastSentAt) or nil
      if interval then
        Say(string.format("暴力模式｜实际发送间隔 %.3f秒｜事件#%d（FIFO估算：%s）",interval,bruteRun.sendEventCount,matched.kind),"info")
      else
        Say(string.format("暴力模式｜首次实际发送｜事件#%d（FIFO估算：%s）",bruteRun.sendEventCount,matched.kind),"info")
      end
      bruteRun.lastSentAt=sentAt
    end
    if state=="BUYING" and candidate and not candidate.startSentAt then
      candidate.startSentAt=sentAt
      lastStartSentAt=sentAt
      autoSearchDelayUntil=sentAt+SEARCH_INTERVAL
      if candidate.brute then
        local clockText=date("%H:%M:%S")
        if bruteLastActualSentAt then
          Say(string.format("暴力购买实际发送｜本次发送时间 %s｜距上一次实际发送 %.3f 秒",clockText,sentAt-bruteLastActualSentAt),"info")
        else
          Say("暴力购买实际发送｜本次发送时间 "..clockText.."｜首次发送，开始计算间隔。","info")
        end
        bruteLastActualSentAt=sentAt
      end
    elseif state=="CONFIRMING" and candidate and not candidate.confirmSentAt then
      candidate.confirmSentAt=sentAt
    elseif state=="WAIT_RESULTS" and searchSentAt==nil then
      searchSentAt=sentAt
      if autoSearchLastActualSentAt then
        local actualInterval=sentAt-autoSearchLastActualSentAt
        Say(string.format("自动搜索实际发送间隔｜%.3f 秒",actualInterval),"info")
      else
        Say("自动搜索实际发送间隔｜首次实际发送，开始计时。","info")
      end
      autoSearchLastActualSentAt=sentAt
    end
    return
  end
  if event=="AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
    if autoSniping then TryAutoSearch() end
    return
  end
  if not HasValidLicense() then
    if event=="AUCTION_HOUSE_SHOW" then ahIsOpen=true end
    if event=="AUCTION_HOUSE_CLOSED" then ahIsOpen=false end
    ShowActivationUI()
    panel:Hide()
    Bind(false)
    return
  end
  if event=="AUCTION_HOUSE_SHOW" then
    ahIsOpen=true
    LoadDB(false); Refresh(); Say("狙击清单已加载："..#DB.items.." 项。")
  elseif event=="AUCTION_HOUSE_CLOSED" then
    ahIsOpen=false
    autoSniping=false; purchaseSearchPaused=false; UpdateAutoControls(); panel:Hide(); Bind(false); Reset()
  elseif event=="AUCTION_HOUSE_AUCTION_CREATED" then
    if pendingFishingPost then
      local posted=pendingFishingPost
      pendingFishingPost=nil
      fishingSearchPaused=false
      state="IDLE"
      Say("放饵成功："..posted.itemName.." ×1，单价 "..Money(posted.price).."。","success")
      -- 自己投饵成功已确认有一个低价挂单，直接显示绿色准备提醒；
      -- 暴力模式仍不触发普通搜索，避免干扰滚轮直接购买流程。
      if StartTitleAlert then StartTitleAlert(true) end
      if not bruteMode then SearchAuctionItem(posted.itemID,true) end
    end
  elseif event=="AUCTION_MULTISELL_FAILURE" then
    if pendingFishingPost then
      pendingFishingPost=nil
      fishingSearchPaused=false
      state="IDLE"
      Say("放饵失败：服务器未能完成上架。","error")
    end
  elseif event=="ITEM_SEARCH_RESULTS_UPDATED" then
    local itemKey=...
    local resultItemID=type(itemKey)=="table" and tonumber(itemKey.itemID) or nil
    local selected=SelectedItem()
    -- 只处理与当前狙击目标相同的单件搜索事件，其他页面的搜索不能结束本轮狙击。
    if state=="WAIT_RESULTS" and selected and resultItemID==tonumber(selected.itemID) then
      Reset("搜索结果属于单件物品，不属于当前版本支持的 Commodity 商品；本次只支持草药、矿石、布料等可堆叠商品。")
    end
  elseif event=="COMMODITY_SEARCH_RESULTS_UPDATED" or event=="COMMODITY_SEARCH_RESULTS_RECEIVED" then
    local id=...
    if id then currentSearchItemID=tonumber(id) end
    -- 只有本插件当前发起的搜索（WAIT_RESULTS）才处理结果，避免接管其他页面的搜索。
    if id and state=="WAIT_RESULTS" then
      activeItemID=tonumber(id)
      -- 不输出每轮搜索返回计时，保留购买阶段的详细计时。
      local selected=SelectedItem()
      if selected and tonumber(selected.itemID)==tonumber(id) then
        local resultAt=GetTime()
        local searchDuration=searchSentAt and math.max(0,resultAt-searchSentAt) or math.max(0,resultAt-searchStartedAt)
        if searchDuration>AUTO_SEARCH_SLOW_LIMIT then
          RegisterSlowSearch(searchDuration,resultAt)
          return
        else
          autoSearchSlowCount=0
        end
        local minQuantity=(autoSniping and DB.autoMinQuantity2) and 2 or nil
        local cap=PriceCap(selected)
        -- 只扫描一次，始终锁定全局最低价；数量限制只判断最低价这一档是否满足，不寻找次低价。
        local detectedBest,why=Cheapest(id,nil)
        -- 每一轮只处理本轮返回的搜索结果；不因上一轮报价失败而拦截相同最低价。
        local best=detectedBest
        if minQuantity and best and best.quantity<minQuantity then
          best=nil
          why="最低价挂单数量不足限购要求（至少 "..minQuantity.." 个）"
        end
        -- 搜索结果不再逐轮输出价格日志；符合条件的低价提醒仍保留。
        if best and cap>0 and best.unitPrice<cap then
          state,stateStarted="READY",GetTime()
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
            searchSentAt=searchSentAt or searchStartedAt,
            searchDuration=searchDuration,
            searchSequence=searchSequence,
            searchResultEvent=event,
            harvestNumerator=autoHarvestNumerator,
            tolerancePercent=autoTolerancePercent
          }
          local message
          message="发现符合条件的低价！"..tostring(selected.name or ItemName(id)).."：最低 "..Money(best.unitPrice).."/个，搜索可见数量 "..tostring(visibleQuantity).."，本次请求 "..tostring(requestQuantity).." 个（收割 "..autoHarvestNumerator.."/4），最高限价 "..Money(cap).."，报价容忍上限 "..Money(TraditionalQuoteLimit(cap)).."（+"..autoTolerancePercent.."%)。请立即右键购买。"
          if StartTitleAlert then
            -- 发现符合条件的低价商品，一律将标题变红；购买仍必须由玩家右击触发。
            StartTitleAlert(false)
          end
          if StartSniperCountdown then StartSniperCountdown(candidate.itemName) end
          -- 候选和 READY 状态已先写入；提醒优先播放声音，再显示屏幕警告，最后发送聊天文字。
          if PlaySound then
            local sound=(SOUNDKIT and (SOUNDKIT.RAID_WARNING or SOUNDKIT.ALARM_CLOCK_WARNING_3)) or 8959
            pcall(PlaySound,sound,"SFX")
          end
          if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo.RAID_WARNING then
            pcall(RaidNotice_AddMessage,RaidWarningFrame,message,ChatTypeInfo.RAID_WARNING)
          end
          Say(message)
          -- 不在搜索结果事件中购买；等待玩家真实右击，由 Hotkey -> Buy -> Start 触发购买。
        else
          local reason
          if best then
            reason="最低单价 "..Money(best.unitPrice).." 不低于最高限价 "..Money(cap).."；本次没有发现符合条件的低价商品。"
          else
            reason=(why or "没有有效挂单").."；本次没有发现符合条件的低价商品。"
          end
          -- 数量限制开启时，若全局最低价是数量不足 2 个的低价挂单，
          -- 不创建购买候选，但保留绿色标题提醒，明确提示本次不会购买。
          local lowQuantityAlert=minQuantity
            and detectedBest
            and detectedBest.quantity<2
            and cap>0
            and detectedBest.unitPrice<cap
          if lowQuantityAlert then
            Reset()
            if autoSniping then TryAutoSearch() end

          elseif autoSniping then
            Reset()
            TryAutoSearch()
          else
            Reset(reason)
          end
        end
      else
        Reset("返回的搜索结果不是当前选中的狙击目标，本次不购买。")
      end
    end
  elseif event=="COMMODITY_PRICE_UPDATED" then
    if bruteRun.pendingStarts>0 then
      bruteRun.pendingStarts=bruteRun.pendingStarts-1
      bruteRun.quoteCount=bruteRun.quoteCount+1
      local unit,total=...
      unit,total=tonumber(unit),tonumber(total)
      local totalLimit=bruteRun.cap*bruteRun.quantity
      if not unit or not total then
        bruteRun.overLimitCount=bruteRun.overLimitCount+1
        Say("暴力模式｜报价数据无效，已拒绝 Confirm。","error")
        if bruteRun.pendingStarts==0 and bruteRun.confirmPending==0 then
          purchaseSearchPaused=false; Reset(); if bruteMode then state="BRUTE_READY" end
        end
        return
      end
      if unit>bruteRun.cap or total>totalLimit then
        bruteRun.overLimitCount=bruteRun.overLimitCount+1
        Say(string.format("暴力模式｜报价超过最高限价，已拒绝购买！报价 %s/个（上限 %s/个），总价 %s（总价上限 %s）；超价 %d 次。",Money(unit),Money(bruteRun.cap),Money(total),Money(totalLimit),bruteRun.overLimitCount),"error")
        if bruteRun.pendingStarts==0 and bruteRun.confirmPending==0 then
          purchaseSearchPaused=false; Reset(); if bruteMode then state="BRUTE_READY" end
        end
        return
      end
      local confirmOK,confirmErr=pcall(C_AuctionHouse.ConfirmCommoditiesPurchase,bruteRun.itemID,bruteRun.quantity)
      if confirmOK then
        bruteRun.confirmCount=bruteRun.confirmCount+1
        bruteRun.confirmPending=bruteRun.confirmPending+1
        bruteRun.sendQueue[#bruteRun.sendQueue+1]={kind="Confirm"}
        Say(string.format("暴力模式｜报价→Confirm #%d｜待成交 %d｜报价 %d｜Start %d｜待报价 %d",bruteRun.confirmCount,bruteRun.confirmPending,bruteRun.quoteCount,bruteRun.startCount,bruteRun.pendingStarts),"info")
      else
        Say("暴力模式｜Confirm调用失败｜"..tostring(confirmErr),"error")
      end
      if bruteRun.pendingStarts==0 and bruteRun.confirmPending==0 then
        purchaseSearchPaused=false; Reset(); if bruteMode then state="BRUTE_READY" end
      end
      return
    end
    if state~="BUYING" or not candidate then return end
    local unit,total=...
    unit,total=tonumber(unit),tonumber(total)
    if not unit or not total then RefreshAfterPurchaseFailure("报价无效"); return end
    local quoteAt=GetTime()
    candidate.quoteAt=quoteAt
    local quoteDelay=math.max(0,quoteAt-(tonumber(candidate.buyStartedAt) or quoteAt))
    quote={unitPrice=unit,totalPrice=total,responseTime=quoteDelay}
    local old=candidate
    local quoteLimit=old.brute and tonumber(old.cap) or TraditionalQuoteLimit(old.cap,old.tolerancePercent)
    local totalLimit=quoteLimit*old.quantity
    if unit>quoteLimit or total>totalLimit then
      local msg
      if old.brute then
        msg="报价超限"
      else
        local searchedPrice=tonumber(old.listedUnitPrice) or 0
        local searchDelay=tonumber(old.searchDuration) or 0
        if autoSniping then
          msg="报价失败：服务器 "..Money(unit).."/个；已取消，继续搜索。\n"..PurchaseTimingText(old,quoteAt)
        else
          msg="报价超限：搜索最低 "..Money(searchedPrice).."/个，服务器报价 "..Money(unit).."/个；本次已取消。\n"..PurchaseTimingText(old,quoteAt)
        end
      end
      RefreshAfterPurchaseFailure(msg,false)
      return
    end
    state,stateStarted="CONFIRMING",GetTime()
      candidate.confirmCallAt=GetTime()
    candidate.confirmSentAt=nil
    local ok,e=pcall(C_AuctionHouse.ConfirmCommoditiesPurchase,candidate.itemID,candidate.quantity)
    if not ok then RefreshAfterPurchaseFailure(candidate.brute and "确认失败" or (autoSniping and "确认失败，继续搜索。" or ("确认购买失败："..tostring(e)))); return end
    if not autoSniping and not candidate.brute then Say("报价符合上限："..Money(unit).."/个，正在确认成交。") end
  elseif event=="COMMODITY_PRICE_UNAVAILABLE" then
    if bruteRun.pendingStarts>0 then
      bruteRun.pendingStarts=bruteRun.pendingStarts-1
      bruteRun.unavailableCount=bruteRun.unavailableCount+1
      Say(string.format("暴力模式｜无报价返回｜报价 %d｜无报价 %d｜Start %d｜待报价 %d",bruteRun.quoteCount,bruteRun.unavailableCount,bruteRun.startCount,bruteRun.pendingStarts),"info")
      if bruteRun.pendingStarts==0 and bruteRun.confirmPending==0 then
        purchaseSearchPaused=false; Reset(); if bruteMode then state="BRUTE_READY" end
      end
      return
    end
    if state=="BUYING" and candidate then
      RefreshAfterPurchaseFailure(candidate.brute and "价格不可用" or (autoSniping and nil or "商品价格已不可用，旧候选已作废。" ))
    end
  elseif event=="COMMODITY_PURCHASE_SUCCEEDED" then
    if candidate and candidate.brute then
      local successAt=GetTime()
      if bruteRun.confirmPending>0 and (not bruteRun.lastSuccessEventAt or successAt-bruteRun.lastSuccessEventAt>0.15) then
        bruteRun.confirmPending=bruteRun.confirmPending-1
        bruteRun.purchaseSuccessCount=bruteRun.purchaseSuccessCount+1
        bruteRun.lastSuccessEventAt=successAt
        Say(string.format("暴力模式｜购买成功事件｜成功 %d｜失败 %d｜待成交 %d",bruteRun.purchaseSuccessCount,bruteRun.purchaseFailedCount,bruteRun.confirmPending),"success")
      end
      if bruteRun.pendingStarts==0 and bruteRun.confirmPending==0 then
        purchaseSearchPaused=false; Reset(); if bruteMode then state="BRUTE_READY" end
      end
      return
    end
    if candidate and (state=="BUYING" or state=="CONFIRMING") then
      local id,qty=candidate.itemID,candidate.quantity
      local unit=quote and quote.unitPrice or candidate.listedUnitPrice
      local total=quote and quote.totalPrice or unit*qty
      local resultAt=GetTime()
      Say("购买成功："..ItemName(id).." ×"..qty.."，单价 "..Money(unit).."，总价 "..Money(total).."。","success")
      Say(PurchaseTimingText(candidate,resultAt),"success")
      purchaseSearchPaused=false
      Reset()
      if autoSniping then TryAutoSearch() end
    end
  elseif event=="COMMODITY_PURCHASED" then
    local id,qty=...
    if candidate and candidate.brute and tonumber(id)==bruteRun.itemID then
      local successAt=GetTime()
      if bruteRun.confirmPending>0 and (not bruteRun.lastSuccessEventAt or successAt-bruteRun.lastSuccessEventAt>0.15) then
        bruteRun.confirmPending=bruteRun.confirmPending-1
        bruteRun.purchaseSuccessCount=bruteRun.purchaseSuccessCount+1
        bruteRun.lastSuccessEventAt=successAt
        Say(string.format("暴力模式｜实际购买成功｜商品 %s ×%s｜成功 %d｜失败 %d｜待成交 %d",ItemName(bruteRun.itemID),tostring(qty or bruteRun.quantity),bruteRun.purchaseSuccessCount,bruteRun.purchaseFailedCount,bruteRun.confirmPending),"success")
      end
      if bruteRun.pendingStarts==0 and bruteRun.confirmPending==0 then
        purchaseSearchPaused=false; Reset(); if bruteMode then state="BRUTE_READY" end
      end
      return
    end
    if candidate and id==candidate.itemID and (state=="BUYING" or state=="CONFIRMING") then
      qty=tonumber(qty) or candidate.quantity
      local unit=quote and quote.unitPrice or candidate.listedUnitPrice
      local total=quote and quote.totalPrice or unit*qty
      local resultAt=GetTime()
      Say("购买成功："..ItemName(id).." ×"..qty.."，单价 "..Money(unit).."，总价 "..Money(total).."。","success")
      Say(PurchaseTimingText(candidate,resultAt),"success")
      purchaseSearchPaused=false
      Reset()
      if autoSniping then TryAutoSearch() end
    end
  elseif event=="COMMODITY_PURCHASE_FAILED" then
    if candidate and candidate.brute and bruteRun.confirmPending>0 then
      bruteRun.confirmPending=bruteRun.confirmPending-1
      bruteRun.purchaseFailedCount=bruteRun.purchaseFailedCount+1
      Say(string.format("暴力模式｜购买失败｜成功 %d｜失败 %d｜待成交 %d",bruteRun.purchaseSuccessCount,bruteRun.purchaseFailedCount,bruteRun.confirmPending),"error")
      if bruteRun.pendingStarts==0 and bruteRun.confirmPending==0 then
        purchaseSearchPaused=false; Reset(); if bruteMode then state="BRUTE_READY" end
      end
      return
    end
    if candidate and (state=="BUYING" or state=="CONFIRMING") then
      local timing=PurchaseTimingText(candidate,GetTime())
      RefreshAfterPurchaseFailure("商品可能已被抢先买走\n"..timing,true)
    end
  end
end)
ADDON:SetScript("OnUpdate",function(_,elapsed)
  if not HasValidLicense() then
    Bind(false); return
  end
  searchPollElapsed=searchPollElapsed+(elapsed or 0)
  local now=GetTime()
  local throttleReady=ReadThrottleReady()
  if throttleReady==false then
    if not throttleReadyWasFalse then
      throttleReadyWasFalse=true
      throttleReadyFalseAt=now
      Say("Ready=false，开始记录恢复时间。","info")
    end
  elseif throttleReady==true and throttleReadyWasFalse then
    local readyDelay=throttleReadyFalseAt and math.max(0,now-throttleReadyFalseAt) or 0
    Say(string.format("Ready恢复true｜本次 Ready=false 持续 %.3f 秒。",readyDelay),"info")
    throttleReadyWasFalse=false
    throttleReadyFalseAt=nil
  end
  if autoSearchDelayUntil>0 and now>=autoSearchDelayUntil then
    autoSearchDelayUntil=0
    if autoSniping and ahIsOpen and state=="IDLE" then TryAutoSearch() end
  end
  if autoSearchPauseUntil>0 then
    if now>=autoSearchPauseUntil then
      autoSearchPauseUntil=0
      autoSearchSlowCount=0
      UpdateAutoControls()
      Say("全局 60 秒异常冷却结束；自动搜索（若已开启）恢复。","success")
      TryAutoSearch()
    else
      UpdateAutoControls()
    end
  end
  if state=="WAIT_RESULTS" then
    local timingStart=searchSentAt or searchStartedAt
    if timingStart and timingStart>0 and now-timingStart>AUTO_SEARCH_SLOW_LIMIT then
      RegisterSlowSearch(now-timingStart,now)
    end
  end
  if searchPollElapsed>=0.20 then
    searchPollElapsed=0
    if ahIsOpen then SyncSearchItem() end
  end
  local f=GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
  local typing=f and f.IsObjectType and f:IsObjectType("EditBox")
  Bind(ahIsOpen and not typing)
  if state=="CLEANING" and cleanupUntil>0 and GetTime()>=cleanupUntil then
    cleanupUntil=0
    purchaseSearchPaused=false
    stateStarted=0
    if cleanupWasBrute then
      state="BRUTE_READY"
      if autoSniping then
        state="IDLE"
        TryAutoSearch()
      end
    else
      state="IDLE"
      if autoSniping then TryAutoSearch() end
    end
    cleanupWasBrute=false
  end
  -- 自动搜索只由 Ready 事件驱动。
  if pendingFishingPost and GetTime()-(pendingFishingPost.startedAt or 0)>8 then
    pendingFishingPost=nil
    fishingSearchPaused=false
    state="IDLE"
    Say("放饵请求已发出，但暂未收到服务器成功事件；请查看我的拍卖确认是否上架。","error")
  end
  if state=="WAIT_RESULTS" and stateStarted>0 and GetTime()-stateStarted>4.0 then
    -- 兜底处理：正常情况下 0.5 秒检测已先行作废；这里覆盖发送时间异常缺失的情况。
    RegisterSlowSearch(GetTime()-stateStarted,GetTime())
  elseif state=="READY" and stateStarted>0 and GetTime()-stateStarted>1.5 then
    -- 候选过期后清除本地缓存；自动搜索模式立即尝试下一轮，仍受 Ready gate 约束。
    if autoSniping then
      Reset()
      TryAutoSearch()
    else
      Reset("低价结果已过期（超过 1.5 秒），请等待自动搜索或重新投饵。","error")
    end
  elseif (state=="BUYING" or state=="CONFIRMING") and stateStarted>0 and GetTime()-stateStarted>5
    and not (candidate and candidate.brute and (bruteRun.pendingStarts>0 or bruteRun.confirmPending>0)) then
    RefreshAfterPurchaseFailure(candidate and candidate.brute and "响应超时" or (autoSniping and "服务器响应超时，继续搜索。" or "等待服务器响应超时，旧候选已作废。" ))
  end
end)
SLASH_AHLS1="/ahsniper"
SlashCmdList.AHLS=function(msg)
  local cmd=(msg or ""):lower():match("^%s*(.-)%s*$")
  if cmd=="status" or cmd=="" then
    local selected=SelectedItem()
    Say("清单项目："..#DB.items.."；当前目标："..(selected and selected.name or "无").."；最高单价："..Money(selected and PriceCap(selected) or 0).."；状态："..state); return
  end
  if cmd=="license" then
    local globalDB=AHLightningSniperAccountDB
    local globalLicenses=type(globalDB)=="table" and globalDB.licenses or nil
    local licenses=DB.licenses
    local realmType=CurrentRealmType()
    local faction=CurrentFaction()
    local key=realmType and faction and (string.lower(realmType).."_"..string.lower(faction)) or "无法生成"
    local license=type(licenses)=="table" and licenses[key] or nil
    Say("授权诊断｜插件版本："..tostring(GetAddOnMetadata and GetAddOnMetadata("AHLightningSniper","Version") or "未知"))
    Say("数据库引用一致："..tostring(DB==globalDB).."；全局数据库类型："..type(globalDB).."；运行数据库类型："..type(DB))
    Say("当前规则集："..tostring(realmType).."；当前阵营："..tostring(faction).."；计算授权槽："..tostring(key))
    Say("授权表类型："..type(licenses).."；全局授权表类型："..type(globalLicenses).."；目标授权记录："..type(license))
    if type(license)=="table" then
      Say("记录字段｜tier="..tostring(license.tier).."；realmType="..tostring(license.realmType).."；faction="..tostring(license.faction).."；activatedAt="..tostring(license.activatedAt))
    end
    Say("授权判断结果："..tostring(HasValidLicense()).."；启动检查等待中："..tostring(licenseCheckPending))
    return
  end
  if cmd=="reset" then Reset("已重置。"); return end
  Say("命令：/ahsniper status、/ahsniper reset、/ahsniper license")
end

-- 激活窗口由 PLAYER_LOGIN / PLAYER_ENTERING_WORLD 的延迟授权检查统一控制。
