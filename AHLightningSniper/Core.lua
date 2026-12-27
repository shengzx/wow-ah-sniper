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
local autoSniping, autoInterval, autoNextScanAt = false, tonumber(DB.autoInterval) or 1.0, 0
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
local cleanupItemID=nil
local cleanupWasBrute=false
local CLEANUP_DELAY=0.8
local bruteQuantity=tonumber(DB.bruteQuantity) or 3
local autoHarvestNumerator=tonumber(DB.autoHarvestNumerator) or 2
local autoTolerancePercent=tonumber(DB.autoTolerancePercent) or 10
if autoHarvestNumerator<1 or autoHarvestNumerator>4 or autoHarvestNumerator%1~=0 then autoHarvestNumerator=2 end
if autoTolerancePercent~=1 and autoTolerancePercent~=5 and autoTolerancePercent~=10 and autoTolerancePercent~=15 and autoTolerancePercent~=20 then autoTolerancePercent=10 end
if bruteQuantity~=3 and bruteQuantity~=5 and bruteQuantity~=10 and bruteQuantity~=20 and bruteQuantity~=50 and bruteQuantity~=100 and bruteQuantity~=200 then bruteQuantity=3 end
if autoInterval~=0.1 and autoInterval~=0.3 and autoInterval~=0.5 and autoInterval~=1.0 then autoInterval=1.0 end
DB.autoMinQuantity2 = DB.autoMinQuantity2 == true
local autoButton, intervalButton, minQuantityCheckbox, bruteModeButton, bruteQuantityButton, bruteQuantityButtons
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
-- 节流专项测试：记录真实 Search 发送间隔、Search 后恢复时间，以及 Start 的实际发送延迟。
local throttleLastAction = {kind="未知/外部操作", at=0, sentAt=0, readyAtCall=nil}
local lastSearchSentAt, lastSearchRecovery = 0, nil
local searchAwaitingReady = false
local browseAwaitingReady, browseStartedAt = false, 0
local itemKeyTestAwaitingReady, itemKeyTestAwaitingResults = false, false
local itemKeyTestStartedAt, itemKeyTestItemID = 0, nil
-- 手动节流测试请求按调用顺序排队；MESSAGE_SENT 无 request ID，只能在隔离测试时按 FIFO 匹配。
local throttleTestQueue = {}
-- 自动对照测试：每 0.1 秒交替发送普通搜索与单目标摘要搜索，短时运行后自动停止。
local autoApiTestActive, autoApiTestElapsed, autoApiTestNextAt = false, 0, 0
local autoApiTestItemID, autoApiTestItemKey, autoApiTestSorts = nil, nil, nil
local autoApiTestNextKind, autoApiTestCalls, autoApiTestLogUntil = "SearchQuery", 0, 0
local lastSearchReadyAtSend = nil
local pendingStartAnalysis = nil
-- 每次狙击搜索递增序号；候选绑定到产生它的搜索轮次，避免复用旧候选。
local searchSequence, searchStartedAt = 0, 0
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
local function MarkThrottleAction(kind)
  local now=GetTime()
  local ready=ReadThrottleReady()
  throttleLastAction={kind=kind,at=now,sentAt=0,readyAtCall=ready}
  if kind=="Start" then
    -- 暂存最近一次 Search 实际发送状态与 Start 调用状态；
    -- 等收到真正的 MESSAGE_SENT 事件时，再一次性输出完整分析日志。
    pendingStartAnalysis={
      searchSentAt=lastSearchSentAt,
      searchReady=lastSearchReadyAtSend,
      startCallAt=now,
      startReady=ready
    }
    searchAwaitingReady=false
  end
end

-- 授权系统：第二批激活码统一自生成起 7 天内可使用；成功激活后账号级长期保存。
local LICENSE_EXPIRES_AT = 1798575126 -- 2026-12-29 20:12:06 UTC（第二批生成时间 + 7 天）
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
local function Reset(msg,kind,immediateAutoScan)
  if StopTitleAlert then StopTitleAlert() end
  state,activeItemID,candidate,quote="IDLE",nil,nil,nil; stateStarted=0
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
    MarkThrottleAction("Other/UI搜索")
    local ok,err=pcall(bar.StartSearch,bar)
    if not ok then Say("SearchBar:StartSearch 调用失败："..tostring(err)); return false end
    Say("已调用拍卖行界面搜索流程："..name.."。")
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
      MarkThrottleAction("Other/UI搜索按钮")
      local ok,err=pcall(button.Click,button)
      if ok then Say("已触发拍卖行搜索按钮："..name.."。"); return true end
    end
  end
  Say("搜索文字已填入，但找不到 StartSearch 或可用搜索按钮；未能确认页面刷新。")
  return false
end
local TryAutoSearch
local StopAutoSniping
local function SearchAuctionItem(itemID,forSniping)
  if purchaseSearchPaused then return false end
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
    state,activeItemID,candidate,quote="WAIT_RESULTS",nil,nil,nil
    stateStarted=searchStartedAt
  end
  MarkThrottleAction("Search")
  local ok,err=pcall(api.SendSearchQuery,itemKey,{},false)
  if not ok then
    if forSniping then
      Reset("调用原生搜索 API 失败："..tostring(err))
    else
      Say("调用原生拍卖行搜索失败："..tostring(err))
    end
    return false
  end
  return true
end
-- 自动狙击只在客户端 Ready 事件后搜索；若事件已在结果返回前到达，则结果处理时补一次状态检查。
TryAutoSearch=function()
  if not autoSniping or not ahIsOpen or fishingSearchPaused or purchaseSearchPaused or state~="IDLE" then return false end
  if ReadThrottleReady()~=true then return false end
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
-- 只有客户端明确返回购买失败时才执行清理；报价超限等其他流程不清理。
local function RefreshAfterPurchaseFailure(itemID,message,shouldCleanup,diagnostics)
  itemID=tonumber(itemID)
  local wasBrute=candidate and candidate.brute==true
  if shouldCleanup then
    cleanupItemID=itemID or (candidate and candidate.itemID)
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
      MarkThrottleAction("Cancel")
      local ok,err=pcall(cancelFn)
      if not ok then Say("购买失败清理调用异常："..tostring(err),"error") end
    else
      Say("购买失败清理失败：客户端没有 CancelCommoditiesPurchase 接口。","error")
    end
    Say("购买失败，其他人手速更快被抢走了！","error")
    return
  end

  purchaseSearchPaused=false
  if wasBrute then
    state,activeItemID,candidate,quote="BRUTE_READY",nil,nil,nil
    stateStarted=0
    if message then Say(message,"error") end
  else
    Reset(message,"error",true)
    if diagnostics then
      local searchCallDoneAt
      if ahIsOpen and itemID then
        if autoSniping then TryAutoSearch() else SearchAuctionItem(itemID,true) end
        searchCallDoneAt=GetTime()
      end
      local function elapsed(fromAt,toAt)
        if not fromAt or not toAt then return "N/A" end
        return string.format("%.3f",math.max(0,toAt-fromAt))
      end
      Say("报价失败时间拆分｜发现→右击 "..elapsed(diagnostics.foundAt,diagnostics.clickAt)
        .." 秒；右击→购买请求 "..elapsed(diagnostics.clickAt,diagnostics.buyStartedAt)
        .." 秒；购买请求→收到报价 "..elapsed(diagnostics.buyStartedAt,diagnostics.quoteAt)
        .." 秒；收到报价→判断失败 "..elapsed(diagnostics.quoteAt,diagnostics.failedAt)
        .." 秒；失败→下一轮搜索请求 "..elapsed(diagnostics.failedAt,searchCallDoneAt).." 秒。")
    elseif ahIsOpen and itemID then
      if autoSniping then TryAutoSearch() else SearchAuctionItem(itemID,true) end
    end
  end
end
local function StartSearch(selected)
  if not selected then return end
  SearchAuctionItem(selected.itemID,true)
end
local function Buy(selected)
  local clickAt=GetTime()
  if not selected then Reset("当前没有选中的狙击目标。","error"); return end
  if not candidate or state~="READY" then
    Reset("当前没有可用的低价候选，请重新搜索。","error")
    return
  end
  if tonumber(candidate.itemID)~=tonumber(selected.itemID)
    or tonumber(activeItemID)~=tonumber(selected.itemID)
    or tonumber(candidate.searchSequence)~=tonumber(searchSequence) then
    Reset("当前低价候选不是选中目标，已放弃购买。","error")
    return
  end
  candidate.clickAt=clickAt
  -- 使用搜索结果返回时记录的挂单，不再二次扫描/重新搜索。
  -- READY 有效期由 OnUpdate 和此处双重保护，防止按键恰好落在过期边界。
  if GetTime()-(tonumber(candidate.foundAt) or stateStarted)>1.5 then
    if autoSniping then
      Reset()
    else
      Reset("低价结果已过期（超过 1.5 秒），请重新搜索。","error")
    end
    return
  end
  local cap=PriceCap(selected)
  if cap<=0 then Reset("请先为当前清单物品设置大于 0 的最高单价。","error"); return end
  if cap~=tonumber(candidate.cap) or tonumber(candidate.listedUnitPrice)>=cap then
    Reset("最高限价已变化或候选价格不再符合条件，请重新搜索。","error")
    return
  end
  local requestAt=GetTime()
  purchaseSearchPaused=true
  state,stateStarted="BUYING",requestAt
  local failedItemID=candidate.itemID
  local requestItemID,requestQuantity=candidate.itemID,candidate.quantity
  if StopTitleAlert then StopTitleAlert() end
  candidate.buyStartedAt=GetTime()
  MarkThrottleAction("Start")
  local ok,e=pcall(C_AuctionHouse.StartCommoditiesPurchase,requestItemID,requestQuantity)
  if not ok then
    if autoSniping then
      StopAutoSniping("自动购买请求调用失败，已停止自动狙击："..tostring(e))
    else
      RefreshAfterPurchaseFailure(failedItemID,"发起购买报价失败："..tostring(e))
    end
    return
  end
  if not autoSniping then Say("已请求购买 "..ItemName(requestItemID).." ×"..requestQuantity.."，正在核对服务器报价。") end
end
local function StartBrutePurchase(selected)
  if state=="CLEANING" then Say("清理尚未结束，暂不接受下一轮购买。","error"); return end
  if state=="BUYING" or state=="CONFIRMING" then Say("上一笔购买仍在处理中，忽略本次滚轮请求。","info"); return end
  if not selected then Say("暴力模式：请先在狙击清单中选中目标。","error"); return end
  local cap=PriceCap(selected)
  if cap<=0 then Say("暴力模式：请先设置大于 0 的最高单价。","error"); return end
  if not C_AuctionHouse or type(C_AuctionHouse.StartCommoditiesPurchase)~="function" then
    Say("当前客户端没有可用的商品购买接口。","error"); return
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
  purchaseSearchPaused=true
  state,stateStarted="BUYING",GetTime()
    
  if StopTitleAlert then StopTitleAlert() end
  candidate.buyStartedAt=GetTime()
  MarkThrottleAction("Start")
  local ok,err=pcall(C_AuctionHouse.StartCommoditiesPurchase,candidate.itemID,candidate.quantity)
  if not ok then
    RefreshAfterPurchaseFailure(candidate.itemID,"请求失败")
    return
  end
end
local function Hotkey()
  if bruteMode then return end
  if not HasValidLicense() then ShowActivationUI(); return end
  if not ahIsOpen then Say("收到右键操作，但拍卖行未打开。"); return end
  local selected=SelectedItem()
  if not selected then Say("狙击清单没有选中目标，右键不会执行搜索或购买。"); return end
  if state=="IDLE" then
    if bruteMode then StartBrutePurchase(selected) else StartSearch(selected) end
  elseif state=="WAIT_RESULTS" then Say("搜索结果尚未返回，请稍候。")
  elseif state=="READY" then Buy(selected)
  elseif state=="BUYING" or state=="CONFIRMING" then
    -- 狙击过程中忽略重复右键，不重复请求购买。
    return
  end
end
local key=CreateFrame("Button","AHLightningSniperHotkeyButton",UIParent)
key:SetSize(1,1); key:SetPoint("TOPLEFT",UIParent,"TOPLEFT",-100,100); key:RegisterForClicks("AnyUp"); key:SetScript("OnClick",Hotkey); key:Show()
local function BruteWheelPurchase()
  if not bruteMode or not ahIsOpen or not HasValidLicense() then return end
  if state~="IDLE" and state~="BRUTE_READY" then return end
  StartBrutePurchase(SelectedItem())
end
local wheelUpButton=CreateFrame("Button","AHLightningSniperWheelUpButton",UIParent)
wheelUpButton:SetSize(1,1); wheelUpButton:SetPoint("TOPLEFT",UIParent,"TOPLEFT",-110,110)
wheelUpButton:RegisterForClicks("AnyUp"); wheelUpButton:SetScript("OnClick",BruteWheelPurchase); wheelUpButton:Show()
local wheelDownButton=CreateFrame("Button","AHLightningSniperWheelDownButton",UIParent)
wheelDownButton:SetSize(1,1); wheelDownButton:SetPoint("TOPLEFT",UIParent,"TOPLEFT",-120,120)
wheelDownButton:RegisterForClicks("AnyUp"); wheelDownButton:SetScript("OnClick",BruteWheelPurchase); wheelDownButton:Show()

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
  MarkThrottleAction("Other/PostCommodity")
  local ok,needsConfirmation=pcall(C_AuctionHouse.PostCommodity,location,3,1,price)
  if not ok then
    pendingFishingPost=nil
    fishingSearchPaused=false
    state="IDLE"
    if autoSniping then autoNextScanAt=GetTime() end
    Say("放饵上架请求失败："..tostring(needsConfirmation),"error")
    return
  end
  if needsConfirmation and type(C_AuctionHouse.ConfirmPostCommodity)=="function" then
    MarkThrottleAction("Other/ConfirmPostCommodity")
    local confirmOK,confirmError=pcall(C_AuctionHouse.ConfirmPostCommodity,location,3,1,price)
    if not confirmOK then
      pendingFishingPost=nil
      fishingSearchPaused=false
      state="IDLE"
      if autoSniping then autoNextScanAt=GetTime() end
      Say("放饵确认失败："..tostring(confirmError),"error")
      return
    end
  elseif needsConfirmation then
    pendingFishingPost=nil
    fishingSearchPaused=false
    state="IDLE"
    if autoSniping then autoNextScanAt=GetTime() end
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
    if bruteMode then
      ok,err=pcall(function()
        SetOverrideBindingClick(bindingOwner,true,"MOUSEWHEELUP","AHLightningSniperWheelUpButton","LeftButton")
        SetOverrideBindingClick(bindingOwner,true,"MOUSEWHEELDOWN","AHLightningSniperWheelDownButton","LeftButton")
      end)
      if not ok then Say("暴力模式滚轮绑定失败："..tostring(err)) end
    else
      ok,err=pcall(SetOverrideBindingClick,bindingOwner,true,"BUTTON2","AHLightningSniperHotkeyButton","RightButton")
      if not ok then Say("鼠标右键绑定失败："..tostring(err)) end
    end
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

-- 单目标摘要查询实验：只查询当前选中的商品，不触碰正常狙击搜索流程。
local browseQueryButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
browseQueryButton:SetSize(110,25)
browseQueryButton:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-20,-118)
browseQueryButton:SetText("单目标摘要测试")
browseQueryButton:SetScript("OnClick",function()
  if not ahIsOpen then Say("请先打开拍卖行。","error"); return end
  local api=C_AuctionHouse
  if not api or type(api.SearchForItemKeys)~="function" then
    Say("当前客户端没有 SearchForItemKeys API。","error")
    return
  end
  local selected=SelectedItem()
  local itemID=selected and tonumber(selected.itemID)
  if not itemID then Say("单目标摘要测试失败：请先选中一个狙击目标。","error"); return end
  local sortEnum=Enum and Enum.AuctionHouseSortOrder
  if type(sortEnum)~="table" or sortEnum.Price==nil then
    Say("单目标摘要测试失败：客户端缺少价格排序枚举。","error")
    return
  end
  local key
  if type(api.MakeItemKey)=="function" then
    local keyOK,value=pcall(api.MakeItemKey,itemID)
    if keyOK then key=value end
  end
  if type(key)~="table" then
    Say("单目标摘要测试失败：无法创建 ItemKey。","error")
    return
  end
  local sorts={{sortOrder=sortEnum.Price,reverseSort=false}}
  local before=ReadThrottleReady()
  MarkThrottleAction("ItemKeys")
  itemKeyTestStartedAt=GetTime()
  itemKeyTestItemID=itemID
  itemKeyTestAwaitingResults=true
  local testRecord={kind="ItemKeys",at=GetTime()}
  throttleTestQueue[#throttleTestQueue+1]=testRecord
  local ok,err=pcall(api.SearchForItemKeys,{key},sorts)
  local after=ReadThrottleReady()
  itemKeyTestAwaitingReady=ok and after==false
  if not ok then
    for i=#throttleTestQueue,1,-1 do
      if throttleTestQueue[i]==testRecord then table.remove(throttleTestQueue,i); break end
    end
    itemKeyTestAwaitingReady=false
    itemKeyTestAwaitingResults=false
    Say("单目标摘要调用失败："..tostring(err),"error")
    return
  end
  Say("单目标摘要测试｜目标="..tostring(selected.name or ItemName(itemID))
    .."｜ItemID="..itemID.."｜传入ItemKey数量=1"
    .."｜调用前Ready="..tostring(before).."｜调用后Ready="..tostring(after).."。","info")
end)

-- 普通搜索测试：调用正式狙击流程使用的 SendSearchQuery，但不改变狙击状态，也不触发购买。
local normalSearchTestButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
normalSearchTestButton:SetSize(110,25)
normalSearchTestButton:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-136,-118)
normalSearchTestButton:SetText("普通搜索测试")
normalSearchTestButton:SetScript("OnClick",function()
  if not ahIsOpen then Say("请先打开拍卖行。","error"); return end
  local api=C_AuctionHouse
  if not api or type(api.SendSearchQuery)~="function" or type(api.MakeItemKey)~="function" then
    Say("当前客户端没有可用的 SendSearchQuery API。","error")
    return
  end
  local selected=SelectedItem()
  local itemID=selected and tonumber(selected.itemID)
  if not itemID then Say("普通搜索测试失败：请先选中一个狙击目标。","error"); return end
  local keyOK,itemKey=pcall(api.MakeItemKey,itemID)
  if not keyOK or type(itemKey)~="table" then
    Say("普通搜索测试失败：无法创建 ItemKey。","error")
    return
  end
  local before=ReadThrottleReady()
  local testRecord={kind="SearchQuery",at=GetTime()}
  throttleTestQueue[#throttleTestQueue+1]=testRecord
  MarkThrottleAction("SearchTest")
  local ok,err=pcall(api.SendSearchQuery,itemKey,{},false)
  local after=ReadThrottleReady()
  if not ok then
    for i=#throttleTestQueue,1,-1 do
      if throttleTestQueue[i]==testRecord then table.remove(throttleTestQueue,i); break end
    end
    Say("普通搜索调用失败："..tostring(err),"error")
    return
  end
  Say("普通搜索测试｜目标="..tostring(selected.name or ItemName(itemID))
    .."｜ItemID="..itemID.."｜调用前Ready="..tostring(before)
    .."｜调用后Ready="..tostring(after).."。","info")
end)

-- 自动对照测试按钮：每 0.1 秒交替调用两种 API；不启动狙击状态，不触发购买。
local autoApiTestButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
autoApiTestButton:SetSize(110,25)
autoApiTestButton:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-252,-118)
local function StopAutoApiTest(reason)
  if not autoApiTestActive then return end
  autoApiTestActive=false
  autoApiTestLogUntil=GetTime()+20 -- 停止后继续观察队列中请求的发送与结果返回
  autoApiTestButton:SetText("自动搜索测试")
  Say("自动搜索测试停止｜本轮调用次数="..autoApiTestCalls.."（两种 API 交替）｜已排队请求仍可能继续发送并返回结果。"..(reason or ""),"info")
end
local function StartAutoApiTest()
  if not ahIsOpen then Say("请先打开拍卖行。","error"); return end
  local api=C_AuctionHouse
  if not api or type(api.SendSearchQuery)~="function" or type(api.SearchForItemKeys)~="function" or type(api.MakeItemKey)~="function" then
    Say("自动搜索测试失败：客户端缺少所需搜索 API。","error"); return
  end
  local selected=SelectedItem()
  local itemID=selected and tonumber(selected.itemID)
  if not itemID then Say("自动搜索测试失败：请先选中一个狙击目标。","error"); return end
  local keyOK,itemKey=pcall(api.MakeItemKey,itemID)
  if not keyOK or type(itemKey)~="table" then Say("自动搜索测试失败：无法创建 ItemKey。","error"); return end
  local sortEnum=Enum and Enum.AuctionHouseSortOrder
  if type(sortEnum)~="table" or sortEnum.Price==nil then Say("自动搜索测试失败：缺少价格排序枚举。","error"); return end
  autoApiTestItemID=itemID
  autoApiTestItemKey=itemKey
  autoApiTestSorts={{sortOrder=sortEnum.Price,reverseSort=false}}
  autoApiTestActive=true
  autoApiTestElapsed=0
  autoApiTestNextAt=GetTime()
  autoApiTestNextKind="SearchQuery"
  autoApiTestCalls=0
  autoApiTestLogUntil=GetTime()+7
  autoApiTestButton:SetText("停止自动测试")
  Say("自动搜索测试开始｜目标="..tostring(selected.name or ItemName(itemID)).."｜每0.1秒交替调用普通搜索与单目标摘要搜索｜最长2秒，约20次调用｜不购买。","info")
end
autoApiTestButton:SetText("自动搜索测试")
autoApiTestButton:SetScript("OnClick",function()
  if autoApiTestActive then StopAutoApiTest("用户手动停止。") else StartAutoApiTest() end
end)

local listArea=CreateFrame("ScrollFrame",nil,panel,"UIPanelScrollFrameTemplate")
listArea:SetPoint("TOPLEFT",panel,"TOPLEFT",18,-155)
listArea:SetSize(524,177)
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
  if autoButton then autoButton:SetText(autoSniping and "停止自动搜索" or "自动搜索") end
  if intervalButton then intervalButton:SetText(string.format("间隔：%.1f秒",autoInterval)) end
end
StopAutoSniping=function(message)
  autoSniping=false
  if state=="WAIT_RESULTS" or state=="READY" then Reset() end
  UpdateAutoControls()
  if message then Say(message) end
end
local function StartAutoSniping()
  if bruteMode then Say("请先关闭暴力模式，再启动自动搜索。","error"); return end
  local selected=SelectedItem()
  if not selected then Say("请先在狙击清单中选中一个目标。"); return end
  if PriceCap(selected)<=0 then Say("请先为当前目标设置大于 0 的最高单价。"); return end
  if not ahIsOpen then Say("请先打开拍卖行。"); return end
  autoSniping=true
  autoNextScanAt=0
  UpdateAutoControls()
  if not TryAutoSearch() then
    Say("自动搜索已启动｜等待客户端 Ready 恢复事件。","info")
  end
end
autoButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
autoButton:SetSize(112,27)
autoButton:SetPoint("TOPLEFT",panel,"TOPLEFT",390,-358)
autoButton:SetScript("OnClick",function()
  if autoSniping then StopAutoSniping("自动搜索已停止。") else StartAutoSniping() end
end)
intervalButton=CreateFrame("Button",nil,panel,"UIPanelButtonTemplate")
intervalButton:SetSize(105,27)
intervalButton:SetPoint("LEFT",saveItem,"RIGHT",12,0)
intervalButton:SetScript("OnClick",function()
  if autoInterval==0.1 then autoInterval=0.3
  elseif autoInterval==0.3 then autoInterval=0.5
  elseif autoInterval==0.5 then autoInterval=1.0
  else autoInterval=0.1 end
  DB.autoInterval=autoInterval
  SaveDB()
  UpdateAutoControls()
  Say("自动搜索间隔已设为 "..string.format("%.1f",autoInterval).." 秒。")
end)
intervalButton:Hide() -- 自动搜索改为 Ready 事件驱动，旧的固定间隔设置不再使用。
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
bruteQuantityButtons={}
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
  if bruteMode and autoSniping then StopAutoSniping("已停止自动搜索，暴力模式已开启。") end
  if state~="IDLE" then Reset("暴力模式切换，当前购买流程已重置。") end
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
  local savedInterval=tonumber(DB.autoInterval)
  if savedInterval==0.1 or savedInterval==0.3 or savedInterval==0.5 or savedInterval==1.0 then autoInterval=savedInterval end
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
local ev={"PLAYER_LOGIN","PLAYER_ENTERING_WORLD","AUCTION_HOUSE_SHOW","AUCTION_HOUSE_CLOSED","AUCTION_HOUSE_SHOW_ERROR","AUCTION_HOUSE_AUCTION_CREATED","AUCTION_MULTISELL_FAILURE","ITEM_SEARCH_RESULTS_UPDATED","COMMODITY_SEARCH_RESULTS_UPDATED","COMMODITY_SEARCH_RESULTS_RECEIVED","COMMODITY_PRICE_UPDATED","COMMODITY_PRICE_UNAVAILABLE","COMMODITY_PURCHASED","COMMODITY_PURCHASE_FAILED","COMMODITY_PURCHASE_SUCCEEDED","AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED","AUCTION_HOUSE_THROTTLED_MESSAGE_SENT","AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED","AUCTION_HOUSE_THROTTLED_SYSTEM_READY","AUCTION_HOUSE_BROWSE_RESULTS_ADDED","AUCTION_HOUSE_BROWSE_RESULTS_UPDATED","AUCTION_HOUSE_BROWSE_FAILURE"}
for _,e in ipairs(ev) do ADDON:RegisterEvent(e) end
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
    if event=="AUCTION_HOUSE_SHOW" then ahIsOpen=true end
    if event=="AUCTION_HOUSE_CLOSED" then ahIsOpen=false end
    return
  end
  if event=="AUCTION_HOUSE_THROTTLED_SYSTEM_READY" then
    local now=GetTime()
    if searchAwaitingReady and lastSearchSentAt>0 then
      lastSearchRecovery=math.max(0,now-lastSearchSentAt)
      searchAwaitingReady=false
    end
    if browseAwaitingReady then
      Say("摘要测试｜Ready恢复=true｜调用后耗时="..string.format("%.3f",math.max(0,now-browseStartedAt)).."秒。","info")
      browseAwaitingReady=false
    end
    if itemKeyTestAwaitingReady then
      Say("单目标摘要测试｜Ready恢复=true｜调用后耗时="..string.format("%.3f",math.max(0,now-itemKeyTestStartedAt)).."秒。","info")
      itemKeyTestAwaitingReady=false
    end
    if autoSniping then TryAutoSearch() end
    return
  end
  if event=="AUCTION_HOUSE_THROTTLED_MESSAGE_QUEUED"
    or event=="AUCTION_HOUSE_THROTTLED_MESSAGE_SENT"
    or event=="AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED" then
    if event=="AUCTION_HOUSE_THROTTLED_MESSAGE_SENT" then
      local now=GetTime()
      local testRecord=#throttleTestQueue>0 and table.remove(throttleTestQueue,1) or nil
      if testRecord then
        local delay=math.max(0,now-(testRecord.at or now))
        local label=testRecord.kind=="SearchQuery" and "普通搜索测试" or "单目标摘要测试"
        local apiName=testRecord.kind=="SearchQuery" and "SendSearchQuery" or "SearchForItemKeys"
        Say(label.."｜"..apiName.."实际发送｜调用后延迟="..string.format("%.3f",delay)
          .."秒｜发送后Ready="..tostring(ReadThrottleReady()).."。","info")
      else
        local action=throttleLastAction
        action.sentAt=now
        if action.kind=="Search" then
          -- Search 发送时只保存时间与 Ready，不单独打印，避免刷屏。
          lastSearchSentAt=now
          lastSearchReadyAtSend=ReadThrottleReady()
          lastSearchRecovery=nil
          searchAwaitingReady=true
        elseif action.kind=="Browse" then
        local delay=math.max(0,now-(action.at or now))
        Say("摘要测试｜Browse实际发送｜调用后延迟="..string.format("%.3f",delay)
          .."秒｜发送后Ready="..tostring(ReadThrottleReady()).."。","info")
      elseif action.kind=="ItemKeys" then
        local delay=math.max(0,now-(action.at or now))
        Say("单目标摘要测试｜SearchForItemKeys实际发送｜调用后延迟="..string.format("%.3f",delay)
          .."秒｜发送后Ready="..tostring(ReadThrottleReady()).."。","info")
      elseif action.kind=="Start" and pendingStartAnalysis then
        local p=pendingStartAnalysis
        local actualReady=ReadThrottleReady()
        local searchTime=p.searchSentAt and p.searchSentAt>0 and string.format("%.3f",p.searchSentAt).."秒" or "N/A"
        local searchReady=tostring(p.searchReady)
        local startCallTime=string.format("%.3f",p.startCallAt)
        local actualStartTime=string.format("%.3f",now)
        local searchToStart=p.searchSentAt and p.searchSentAt>0
          and string.format("%.3f",math.max(0,p.startCallAt-p.searchSentAt)).."秒" or "N/A"
        local startToActual=string.format("%.3f",math.max(0,now-p.startCallAt)).."秒"
        Say("购买节流分析｜Search实际发送="..searchTime.."｜Search发送时Ready="..searchReady
          .."｜Start调用="..startCallTime.."秒｜Start调用时Ready="..tostring(p.startReady)
          .."｜Start实际发送="..actualStartTime.."秒｜发送时Ready="..tostring(actualReady)
          .."｜Search→Start调用="..searchToStart.."｜Start调用→实际发送="..startToActual.."。","info")
        pendingStartAnalysis=nil
        end
      end
    end
    return
  end
  if event=="AUCTION_HOUSE_BROWSE_RESULTS_UPDATED" then
    if autoApiTestLogUntil>GetTime() then
      local rows=type(C_AuctionHouse.GetBrowseResults)=="function" and C_AuctionHouse.GetBrowseResults() or {}
      local total=type(rows)=="table" and #rows or 0
      local found,price,quantity=false,nil,nil
      for i=1,total do
        local row=rows[i]
        local key=type(row)=="table" and row.itemKey or nil
        if type(key)=="table" and tonumber(key.itemID)==tonumber(autoApiTestItemID) then
          found=true; price=tonumber(row.minPrice); quantity=tonumber(row.totalQuantity); break
        end
      end
      Say("自动搜索结果｜摘要API｜时间="..string.format("%.3f",GetTime()).."｜找到目标="..tostring(found)
        .."｜最低价="..tostring(price).."｜总数量="..tostring(quantity).."。","info")
    end
    if itemKeyTestAwaitingResults then
      local rows=type(C_AuctionHouse.GetBrowseResults)=="function" and C_AuctionHouse.GetBrowseResults() or {}
      local total=type(rows)=="table" and #rows or 0
      local found,price,quantity=false,nil,nil
      for i=1,total do
        local row=rows[i]
        local key=type(row)=="table" and row.itemKey or nil
        if type(key)=="table" and tonumber(key.itemID)==tonumber(itemKeyTestItemID) then
          found=true
          price=tonumber(row.minPrice)
          quantity=tonumber(row.totalQuantity)
          break
        end
      end
      Say("单目标摘要结果｜目标ItemID="..tostring(itemKeyTestItemID)
        .."｜摘要总条目="..total.."｜找到目标="..tostring(found)
        .."｜最低价="..tostring(price).."｜总数量="..tostring(quantity).."。","info")
      itemKeyTestAwaitingResults=false
    end
    return
  elseif event=="AUCTION_HOUSE_BROWSE_FAILURE" then
    if itemKeyTestAwaitingResults then
      Say("单目标摘要测试｜服务器返回Browse失败。","error")
      itemKeyTestAwaitingResults=false
    end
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
    throttleLastAction={kind="尚无插件请求/外部操作",at=GetTime(),sentAt=0,readyAtCall=ReadThrottleReady()}
    lastSearchSentAt,lastSearchRecovery=0,nil
    lastSearchReadyAtSend=nil
    pendingStartAnalysis=nil
    searchAwaitingReady=false
    LoadDB(false); Refresh(); Say("狙击清单已加载："..#DB.items.." 项。")
  elseif event=="AUCTION_HOUSE_CLOSED" then
    ahIsOpen=false
    if autoApiTestActive then StopAutoApiTest("拍卖行已关闭。") end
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
      if autoSniping then autoNextScanAt=GetTime() end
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
    if autoApiTestLogUntil>GetTime() and tonumber(id)==tonumber(autoApiTestItemID) then
      local best,why=Cheapest(id,nil)
      Say("自动搜索结果｜普通搜索API｜时间="..string.format("%.3f",GetTime())
        .."｜最低价="..tostring(best and best.unitPrice or "无")
        .."｜最低价数量="..tostring(best and best.quantity or 0).."。","info")
    end
    if id then currentSearchItemID=tonumber(id) end
    -- 只有本插件当前发起的搜索（WAIT_RESULTS）才处理结果，避免接管其他页面的搜索。
    if id and state=="WAIT_RESULTS" then
      activeItemID=tonumber(id)
      local selected=SelectedItem()
      if selected and tonumber(selected.itemID)==tonumber(id) then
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
        if best and not autoSniping then
          Say(tostring(selected.name or ItemName(id)).."｜当前最低价："..Money(best.unitPrice).."/个｜数量："..tostring(best.quantity))
        elseif not best and not autoSniping then
          Say(tostring(selected.name or ItemName(id)).."｜当前最低价：暂无有效挂单｜数量：0")
        end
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
            searchDuration=math.max(0,foundAt-searchStartedAt),
            searchSequence=searchSequence,
            searchResultEvent=event,
            harvestNumerator=autoHarvestNumerator,
            tolerancePercent=autoTolerancePercent
          }
          local message
          if autoSniping then
            message="低价："..tostring(selected.name or ItemName(id)).." "..Money(best.unitPrice).."/个；准备自动购买 "..requestQuantity.."/"..visibleQuantity.." 个。"
          else
            message="发现符合条件的低价！"..tostring(selected.name or ItemName(id)).."：最低 "..Money(best.unitPrice).."/个，搜索可见数量 "..tostring(visibleQuantity).."，本次请求 "..tostring(requestQuantity).." 个（收割 "..autoHarvestNumerator.."/4），最高限价 "..Money(cap).."，报价容忍上限 "..Money(TraditionalQuoteLimit(cap)).."（+"..autoTolerancePercent.."%)。请立即右键购买。"
          end
          if StartTitleAlert then
            local alertQuantity=detectedBest and tonumber(detectedBest.quantity) or visibleQuantity
            StartTitleAlert(alertQuantity<2)
          end
          -- 候选和 READY 状态已先写入；提醒优先播放声音，再显示屏幕警告，最后发送聊天文字。
          if PlaySound then
            local sound=(SOUNDKIT and (SOUNDKIT.RAID_WARNING or SOUNDKIT.ALARM_CLOCK_WARNING_3)) or 8959
            pcall(PlaySound,sound,"SFX")
          end
          if RaidNotice_AddMessage and RaidWarningFrame and ChatTypeInfo and ChatTypeInfo.RAID_WARNING then
            pcall(RaidNotice_AddMessage,RaidWarningFrame,message,ChatTypeInfo.RAID_WARNING)
          end
          Say(message)
          if autoSniping then Buy(selected) end
        else
          local reason
          if best then
            reason="最低单价 "..Money(best.unitPrice).." 不低于最高限价 "..Money(cap).."；没有符合条件的低价商品，下一次右键继续搜索。"
          else
            reason=(why or "没有有效挂单").."；没有符合条件的低价商品，下一次右键继续搜索。"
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
    if state~="BUYING" or not candidate then return end
    local unit,total=...
    unit,total=tonumber(unit),tonumber(total)
    if not unit or not total then RefreshAfterPurchaseFailure(candidate.itemID,"报价无效"); return end
    local quoteAt=GetTime()
    local quoteDelay=math.max(0,quoteAt-(tonumber(candidate.buyStartedAt) or quoteAt))
    quote={unitPrice=unit,totalPrice=total,responseTime=quoteDelay}
    local old=candidate
    local quoteLimit=old.brute and tonumber(old.cap) or TraditionalQuoteLimit(old.cap,old.tolerancePercent)
    local totalLimit=quoteLimit*old.quantity
    if unit>quoteLimit or total>totalLimit then
      local failedAt=GetTime()
      local msg
      if old.brute then
        msg="报价超限"
      else
        local searchedPrice=tonumber(old.listedUnitPrice) or 0
        local searchDelay=tonumber(old.searchDuration) or 0
        if autoSniping then
          msg="报价失败：服务器 "..Money(unit).."/个；搜索 "..string.format("%.2f",searchDelay).." 秒，购买 "..string.format("%.2f",quoteDelay).." 秒。已取消，继续搜索。"
        else
          msg="报价超限：搜索最低 "..Money(searchedPrice).."/个，服务器报价 "..Money(unit).."/个；本次已取消并立即重搜。"
        end
      end
      RefreshAfterPurchaseFailure(old.itemID,msg,false,{
        foundAt=old.foundAt,
        clickAt=old.clickAt,
        buyStartedAt=old.buyStartedAt,
        quoteAt=quoteAt,
        failedAt=failedAt
      })
      return
    end
    state,stateStarted="CONFIRMING",GetTime()
    local failedItemID=candidate.itemID
    local confirmStartedAt=GetTime()
    candidate.confirmStartedAt=confirmStartedAt
    MarkThrottleAction("Confirm")
    local ok,e=pcall(C_AuctionHouse.ConfirmCommoditiesPurchase,candidate.itemID,candidate.quantity)
    if not ok then RefreshAfterPurchaseFailure(failedItemID,candidate.brute and "确认失败" or (autoSniping and "确认失败，继续搜索。" or ("确认购买失败："..tostring(e)))); return end
    if not autoSniping and not candidate.brute then Say("报价符合上限："..Money(unit).."/个，正在确认成交。") end
  elseif event=="COMMODITY_PRICE_UNAVAILABLE" then
    if state=="BUYING" and candidate then
      RefreshAfterPurchaseFailure(candidate.itemID,candidate.brute and "价格不可用" or (autoSniping and nil or "商品价格已不可用，旧候选已作废并刷新。"))
    end
  elseif event=="COMMODITY_PURCHASE_SUCCEEDED" then
    -- 此事件无参数；使用当前待确认订单信息立即释放购买状态。
    if candidate and (state=="BUYING" or state=="CONFIRMING") then
      local id,qty=candidate.itemID,candidate.quantity
      local unit=quote and quote.unitPrice or candidate.listedUnitPrice
      local total=quote and quote.totalPrice or unit*qty
      Say("购买成功："..ItemName(id).." ×"..qty.."，单价 "..Money(unit).."，总价 "..Money(total).."。","success")
      purchaseSearchPaused=false
      Reset()
      if autoSniping then TryAutoSearch() end
    end
  elseif event=="COMMODITY_PURCHASED" then
    local id,qty=...
    if candidate and id==candidate.itemID and (state=="BUYING" or state=="CONFIRMING") then
      qty=tonumber(qty) or candidate.quantity
      local unit=quote and quote.unitPrice or candidate.listedUnitPrice
      local total=quote and quote.totalPrice or unit*qty
      Say("购买成功："..ItemName(id).." ×"..qty.."，单价 "..Money(unit).."，总价 "..Money(total).."。","success")
      purchaseSearchPaused=false
      Reset()
      if autoSniping then TryAutoSearch() end
    end
  elseif event=="COMMODITY_PURCHASE_FAILED" then
    -- 只有正在进行的购买才处理失败事件；READY 阶段的迟到/无关事件不得清掉新候选。
    if candidate and (state=="BUYING" or state=="CONFIRMING") then
      RefreshAfterPurchaseFailure(candidate.itemID,"商品可能已被抢先买走",true)
    end
  -- AUCTION_HOUSE_SHOW_ERROR 是通用界面事件，不用于重置狙击状态；搜索超时由 OnUpdate 处理。
  end
end)
ADDON:SetScript("OnUpdate",function(_,elapsed)
  if not HasValidLicense() then
    if autoApiTestActive then StopAutoApiTest("授权状态不可用。") end
    Bind(false); return
  end
  if autoApiTestActive then
    local now=GetTime()
    autoApiTestElapsed=autoApiTestElapsed+(elapsed or 0)
    if autoApiTestElapsed>=2.0 then
      StopAutoApiTest("达到2秒测试上限。")
    elseif now>=autoApiTestNextAt then
      autoApiTestNextAt=now+0.1
      autoApiTestCalls=autoApiTestCalls+1
      local kind=autoApiTestNextKind
      autoApiTestNextKind=(kind=="SearchQuery") and "ItemKeys" or "SearchQuery"
      local before=ReadThrottleReady()
      local record={kind=kind,at=now,itemID=autoApiTestItemID}
      throttleTestQueue[#throttleTestQueue+1]=record
      local ok,err
      if kind=="SearchQuery" then
        ok,err=pcall(C_AuctionHouse.SendSearchQuery,autoApiTestItemKey,{},false)
      else
        ok,err=pcall(C_AuctionHouse.SearchForItemKeys,{autoApiTestItemKey},autoApiTestSorts)
      end
      local after=ReadThrottleReady()
      if not ok then
        for i=#throttleTestQueue,1,-1 do
          if throttleTestQueue[i]==record then table.remove(throttleTestQueue,i); break end
        end
        Say("自动搜索调用失败｜"..kind.."｜"..tostring(err),"error")
      elseif autoApiTestCalls==1 or autoApiTestCalls%10==0 then
        Say("自动搜索调用#" ..autoApiTestCalls.."｜API="..kind.."｜调用时Ready="..tostring(before)
          .."｜调用后Ready="..tostring(after).."。","info")
      end
    end
  end
  searchPollElapsed=searchPollElapsed+(elapsed or 0)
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
    local itemID=cleanupItemID
    cleanupItemID=nil
    if cleanupWasBrute then
      state="BRUTE_READY"
    else
      state="IDLE"
      if autoSniping then TryAutoSearch()
      elseif ahIsOpen and itemID then SearchAuctionItem(itemID,true) end
    end
    cleanupWasBrute=false
  end
  -- 自动搜索不再按 0.1/0.3/0.5/1 秒轮询；只由 Ready 事件驱动。
  if pendingFishingPost and GetTime()-(pendingFishingPost.startedAt or 0)>8 then
    local pending=pendingFishingPost
    pendingFishingPost=nil
    fishingSearchPaused=false
    state="IDLE"
    if autoSniping then autoNextScanAt=GetTime() end
    Say("放饵请求已发出，但暂未收到服务器成功事件；请查看我的拍卖确认是否上架。","error")
  end
  if state=="WAIT_RESULTS" and stateStarted>0 and GetTime()-stateStarted>4.0 then
    -- 搜索请求等待 4 秒仍无结果时作废本轮，兼容服务器响应稍慢的情况。
    if autoSniping then
      Reset(nil,nil,true)
      TryAutoSearch()
    else
      Reset("搜索超时，本轮作废，请重新搜索。","error",true)
    end
  elseif state=="READY" and stateStarted>0 and GetTime()-stateStarted>1.5 then
    -- 候选过期只清除本地缓存，不额外发起搜索；自动模式按原间隔继续扫描。
    if autoSniping then
      Reset()
    else
      Reset("低价结果已过期（超过 1.5 秒），请重新搜索。","error")
    end
  elseif (state=="BUYING" or state=="CONFIRMING") and stateStarted>0 and GetTime()-stateStarted>5 then
    local failedItemID=candidate and candidate.itemID
    RefreshAfterPurchaseFailure(failedItemID,candidate and candidate.brute and "响应超时" or (autoSniping and "服务器响应超时，继续搜索。" or "等待服务器响应超时，旧候选已作废并刷新。"))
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
