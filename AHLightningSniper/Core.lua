local ADDON = CreateFrame("Frame")
local PREFIX = "|cff33ccff[AH闪电狙击]|r "
AHLightningSniperDB = AHLightningSniperDB or {}
local DB = AHLightningSniperDB
local state, activeItemID, candidate, quote = "IDLE", nil, nil, nil
local stateStarted, ahIsOpen, bindingActive = 0, false, false
local lastHotkey = "尚未收到空格事件"
local diagText
local bindingOwner = CreateFrame("Frame", "AHLightningSniperBindingOwner", UIParent)
bindingOwner:Show()

local function Say(s) if DEFAULT_CHAT_FRAME then DEFAULT_CHAT_FRAME:AddMessage(PREFIX .. tostring(s)) end end
local function Cap()
  return math.max(0, math.floor((tonumber(DB.gold) or 0)*10000 + (tonumber(DB.silver) or 0)*100 + (tonumber(DB.copper) or 0)))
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
local function Reset(msg)
  state,activeItemID,candidate,quote="IDLE",nil,nil,nil; stateStarted=0
  if msg then Say(msg) end
end
local function Usable(b)
  if not b or type(b.Click)~="function" then return false end
  if b.IsObjectType and not b:IsObjectType("Button") then return false end
  if b.IsShown and not b:IsShown() then return false end
  if b.IsEnabled and not b:IsEnabled() then return false end
  return true
end
local function SearchText()
  local ah,browse=_G.AuctionHouseFrame,_G.AuctionFrame
  local candidates={
    ah and ah.SearchBar and ah.SearchBar.SearchBox,
    ah and ah.SearchBar and ah.SearchBar.SearchBox and ah.SearchBar.SearchBox.EditBox,
    ah and ah.BrowseFrame and ah.BrowseFrame.SearchBar and ah.BrowseFrame.SearchBar.SearchBox,
    ah and ah.BrowseFrame and ah.BrowseFrame.SearchBox,
    browse and browse.SearchBox,
    _G.AuctionFrameBrowse and _G.AuctionFrameBrowse.SearchBox,
    _G.AuctionFrameBrowseSearchBox,
    _G.BrowseName
  }
  for i=1,8 do
    local box=candidates[i]
    if box and type(box.GetText)=="function" then
      local ok,value=pcall(box.GetText,box)
      if ok and type(value)=="string" and value:match("%S") then return value end
    end
  end
end
local function ResolveItemID(searchText)
  if not searchText then return nil end
  local id
  if type(GetItemInfoInstant)=="function" then
    local ok,a=pcall(GetItemInfoInstant,searchText)
    if ok then id=tonumber(a) end
  end
  if not id and C_Item and type(C_Item.GetItemInfoInstant)=="function" then
    local ok,a=pcall(C_Item.GetItemInfoInstant,searchText)
    if ok then id=tonumber(a) end
  end
  return id
end
local function Cheapest(id)
  if not C_AuctionHouse or not C_AuctionHouse.GetNumCommoditySearchResults or not C_AuctionHouse.GetCommoditySearchResultInfo then return nil,"当前客户端缺少商品拍卖行查询接口。" end
  local n=C_AuctionHouse.GetNumCommoditySearchResults(id) or 0
  if n<1 then return nil,"当前搜索没有商品结果。" end
  local best
  for i=1,n do
    local info=C_AuctionHouse.GetCommoditySearchResultInfo(id,i)
    if info and tonumber(info.unitPrice) and tonumber(info.quantity) and info.quantity>0 and not info.containsOwnerItem then
      if not best or info.unitPrice<best.unitPrice then best=info end
    end
  end
  if not best then return nil,"没有可购买的有效挂单。" end
  return best
end
local function StartSearch()
  local api=C_AuctionHouse
  if not api or type(api.SendSearchQuery)~="function" or type(api.MakeItemKey)~="function" then
    Say("当前客户端没有可用的原生拍卖行搜索 API。"); return
  end
  local searchText=SearchText()
  if not searchText then
    Say("没有读取到拍卖行搜索框内容。请先在拍卖行搜索框输入物品名称，再按空格。"); return
  end
  local itemID=ResolveItemID(searchText)
  if not itemID or itemID<=0 then
    Say("无法把搜索文字识别为已知物品："..searchText.."。请使用物品完整名称，并确认客户端已缓存该物品。"); return
  end
  local okKey,itemKey=pcall(api.MakeItemKey,itemID)
  if not okKey or not itemKey then Reset("创建物品搜索键失败："..tostring(itemKey)); return end
  state,activeItemID,candidate,quote="WAIT_RESULTS",nil,nil,nil
  stateStarted=GetTime()
  local ok,err=pcall(api.SendSearchQuery,itemKey,{},false)
  if not ok then Reset("调用原生搜索 API 失败："..tostring(err)); return end
  Say("已调用原生搜索 API："..ItemName(itemID).."（ID "..itemID.."）。等待服务器返回结果。")
end
local function Buy()
  if not activeItemID then Say("还没有取得商品搜索结果，请先搜索并等待结果返回。"); return end
  local cap=Cap()
  if cap<=0 then Reset("请先设置大于 0 的最高单价。"); return end
  local r,err=Cheapest(activeItemID)
  if not r then Reset(err); return end
  if r.unitPrice>=cap then Reset("最低单价 "..Money(r.unitPrice).." 不低于上限 "..Money(cap).."，本次放弃。"); return end
  candidate={itemID=activeItemID,quantity=r.quantity,listedUnitPrice=r.unitPrice,cap=cap}
  state,stateStarted="BUYING",GetTime()
  local ok,e=pcall(C_AuctionHouse.StartCommoditiesPurchase,candidate.itemID,candidate.quantity)
  if not ok then Reset("发起购买报价失败："..tostring(e)); return end
  Say("已请求购买 "..ItemName(candidate.itemID).." ×"..candidate.quantity.."，正在核对服务器实际报价。")
end
local function Hotkey()
  lastHotkey = "已收到空格事件：" .. date("%H:%M:%S")
  if diagText then diagText:SetText(lastHotkey) end
  if not ahIsOpen then Say("收到空格，但拍卖行未打开。"); return end
  if state=="IDLE" then StartSearch()
  elseif state=="WAIT_RESULTS" then Say("搜索结果尚未返回，不会重复搜索。")
  elseif state=="READY" then Buy()
  elseif state=="BUYING" or state=="CONFIRMING" then
    -- 狙击过程中忽略重复空格，不刷屏、不重复请求购买。
    return
  end
end
local key=CreateFrame("Button","AHLightningSniperHotkeyButton",UIParent)
key:SetSize(1,1); key:SetPoint("TOPLEFT",UIParent,"TOPLEFT",-100,100); key:RegisterForClicks("AnyUp"); key:SetScript("OnClick",Hotkey); key:Show()
local function Bind(on)
  if type(SetOverrideBindingClick)~="function" or bindingActive==on then return end
  if type(ClearOverrideBindings)=="function" then pcall(ClearOverrideBindings,bindingOwner) end
  if on then
    bindingOwner:Show()
    local ok,err=pcall(SetOverrideBindingClick,bindingOwner,true,"SPACE","AHLightningSniperHotkeyButton","LeftButton")
    bindingActive=ok
    if not ok then Say("空格绑定失败："..tostring(err)) end
  else
    bindingActive=false
  end
end

local panel=CreateFrame("Frame","AHLightningSniperPanel",UIParent)
panel:SetSize(500,178)
panel:SetFrameStrata("DIALOG")
panel:SetClampedToScreen(true)
panel:EnableMouse(true)
panel:SetMovable(true)
panel:RegisterForDrag("LeftButton")
panel:SetScript("OnDragStart",function(self) self:StartMoving() end)
panel:Hide()

-- 显式铺满整个面板的底色纹理，避免客户端 SetBackdrop 不生效时只显示标题栏。
local fullPanelBG=panel:CreateTexture(nil,"BACKGROUND")
fullPanelBG:SetAllPoints(panel)
fullPanelBG:SetTexture("Interface\\\DialogFrame\\\UI-DialogBox-Background")
fullPanelBG:SetVertexColor(0.045,0.035,0.020,0.97)

-- 深色面板背景 + 金色边框；保留对旧客户端 SetBackdrop 的兼容。
if panel.SetBackdrop then
  panel:SetBackdrop({
    bgFile="Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile="Interface\\Tooltips\\UI-Tooltip-Border",
    tile=true,tileSize=16,edgeSize=16,
    insets={left=4,right=4,top=4,bottom=4}
  })
  if panel.SetBackdropColor then panel:SetBackdropColor(0.035,0.025,0.012,0.96) end
  if panel.SetBackdropBorderColor then panel:SetBackdropBorderColor(0.78,0.58,0.20,1) end
end

-- 标题栏
local titleBar=panel:CreateTexture(nil,"BACKGROUND")
titleBar:SetPoint("TOPLEFT",panel,"TOPLEFT",7,-7)
titleBar:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-7,-7)
titleBar:SetHeight(30)
titleBar:SetTexture("Interface\\Tooltips\\UI-Tooltip-Background")
titleBar:SetVertexColor(0.22,0.15,0.045,0.95)

local title=panel:CreateFontString(nil,"OVERLAY","GameFontNormalLarge")
title:SetPoint("LEFT",titleBar,"LEFT",12,0)
title:SetText("|cffffd45cAH闪电狙击|r  |cffd8c28a最高单价|r")

local divider=panel:CreateTexture(nil,"ARTWORK")
divider:SetColorTexture(0.72,0.53,0.20,0.65)
divider:SetPoint("TOPLEFT",panel,"TOPLEFT",15,-43)
divider:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-15,-43)
divider:SetHeight(1)

local function Save()
  DB.gold=tonumber(_G.AHLS_GoldBox:GetText()) or 0
  DB.silver=tonumber(_G.AHLS_SilverBox:GetText()) or 0
  DB.copper=tonumber(_G.AHLS_CopperBox:GetText()) or 0
  Say("最高单价已保存："..Money(Cap()))
end

local function MoneyBox(name,label,x,value)
  local l=panel:CreateFontString(nil,"OVERLAY","GameFontHighlight")
  l:SetPoint("TOPLEFT",panel,"TOPLEFT",x,-54)
  l:SetText(label)
  l:SetTextColor(1,0.84,0.42)

  local e=CreateFrame("EditBox",name,panel,"InputBoxTemplate")
  e:SetSize(82,30)
  e:SetPoint("TOPLEFT",panel,"TOPLEFT",x,-69)
  e:SetAutoFocus(false)
  e:SetNumeric(true)
  e:SetMaxLetters(7)
  e:SetFontObject(GameFontHighlightLarge)
  e:SetText(tostring(value or 0))
  e:SetScript("OnEnterPressed",function(self) self:ClearFocus(); Save() end)
  e:SetScript("OnEscapePressed",function(self) self:ClearFocus() end)
end

MoneyBox("AHLS_GoldBox","金币",20,DB.gold or 0)
MoneyBox("AHLS_SilverBox","银币",132,DB.silver or 0)
MoneyBox("AHLS_CopperBox","铜币",244,DB.copper or 0)

local save=CreateFrame("Button","AHLightningSniperSaveButton",panel,"UIPanelButtonTemplate")
save:SetSize(96,30)
save:SetPoint("TOPLEFT",panel,"TOPLEFT",370,-68)
save:SetText("保存价格")
save:SetScript("OnClick",Save)

local bottomDivider=panel:CreateTexture(nil,"ARTWORK")
bottomDivider:SetColorTexture(0.45,0.35,0.18,0.45)
bottomDivider:SetPoint("TOPLEFT",panel,"TOPLEFT",15,-112)
bottomDivider:SetPoint("TOPRIGHT",panel,"TOPRIGHT",-15,-112)
bottomDivider:SetHeight(1)

local hint=panel:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
hint:SetPoint("BOTTOMLEFT",panel,"BOTTOMLEFT",18,39)
hint:SetText("空格：第一次搜索，结果返回后第二次按限价购买。")
hint:SetTextColor(0.88,0.86,0.80)

diagText=panel:CreateFontString(nil,"OVERLAY","GameFontHighlightSmall")
diagText:SetPoint("BOTTOMLEFT",panel,"BOTTOMLEFT",18,22)
diagText:SetText(lastHotkey)
diagText:SetTextColor(0.62,0.78,0.92)

local test=CreateFrame("Button","AHLightningSniperTestButton",panel,"UIPanelButtonTemplate")
test:SetSize(112,28)
test:SetPoint("BOTTOMRIGHT",panel,"BOTTOMRIGHT",-18,17)
test:SetText("测试空格绑定")
test:SetScript("OnClick",function()
  local focusName="无"
  if type(GetCurrentKeyBoardFocus)=="function" then
    local ok,f=pcall(GetCurrentKeyBoardFocus)
    if ok and f and type(f.GetName)=="function" then
      local good,n=pcall(f.GetName,f); if good and n then focusName=n end
    end
  end
  Say("诊断：AH打开="..tostring(ahIsOpen).."；空格绑定状态="..tostring(bindingActive).."；键盘焦点="..focusName.."；"..lastHotkey)
end)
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
local function Refresh()
  if ahIsOpen then Anchor(); panel:Show() else panel:Hide(); Bind(false) end
end
local ev={"AUCTION_HOUSE_SHOW","AUCTION_HOUSE_CLOSED","AUCTION_HOUSE_SHOW_ERROR","ITEM_SEARCH_RESULTS_UPDATED","COMMODITY_SEARCH_RESULTS_UPDATED","COMMODITY_SEARCH_RESULTS_RECEIVED","COMMODITY_PRICE_UPDATED","COMMODITY_PRICE_UNAVAILABLE","COMMODITY_PURCHASED","COMMODITY_PURCHASE_FAILED","COMMODITY_PURCHASE_SUCCEEDED"}
for _,e in ipairs(ev) do ADDON:RegisterEvent(e) end
ADDON:SetScript("OnEvent",function(_,event,...)
  if event=="AUCTION_HOUSE_SHOW" then ahIsOpen=true; Refresh(); Say("已就绪。设置最高单价后，空格第一次搜索，第二次尝试购买。")
  elseif event=="AUCTION_HOUSE_CLOSED" then ahIsOpen=false; panel:Hide(); Bind(false); Reset()
  elseif event=="ITEM_SEARCH_RESULTS_UPDATED" then
    if state=="WAIT_RESULTS" then
      Reset("搜索结果属于单件物品，不属于当前版本支持的 Commodity 商品；本次只支持草药、矿石、布料等可堆叠商品。")
    end
  elseif event=="COMMODITY_SEARCH_RESULTS_UPDATED" then
    local id=...
    if id and (state=="WAIT_RESULTS" or state=="IDLE" or state=="READY") then
      activeItemID=id
      if state=="WAIT_RESULTS" then state="READY"; stateStarted=GetTime(); Say("商品搜索结果已返回："..ItemName(id).."。再按一次空格尝试购买。") end
    end
  elseif event=="COMMODITY_PRICE_UPDATED" then
    if state~="BUYING" or not candidate then return end
    local unit,total=...
    unit,total=tonumber(unit),tonumber(total)
    if not unit or not total then Reset("服务器报价数据无效，本次放弃。"); return end
    quote={unitPrice=unit,totalPrice=total}
    if unit>=candidate.cap or total>=candidate.cap*candidate.quantity then
      if C_AuctionHouse.CancelCommoditiesPurchase then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
      Reset("服务器实际报价 "..Money(unit).."/个，达到或超过上限 "..Money(candidate.cap).."，已放弃。"); return
    end
    state,stateStarted="CONFIRMING",GetTime()
    local ok,e=pcall(C_AuctionHouse.ConfirmCommoditiesPurchase,candidate.itemID,candidate.quantity)
    if not ok then Reset("确认购买失败："..tostring(e)); return end
    Say("报价符合上限："..Money(unit).."/个，正在确认成交。")
  elseif event=="COMMODITY_PRICE_UNAVAILABLE" then
    if state=="BUYING" then Reset("商品价格已不可用，未购买。") end
  elseif event=="COMMODITY_PURCHASE_SUCCEEDED" then
    -- 此事件无参数；使用当前待确认订单信息立即释放购买状态。
    if candidate and (state=="BUYING" or state=="CONFIRMING") then
      local id,qty=candidate.itemID,candidate.quantity
      local unit=quote and quote.unitPrice or candidate.listedUnitPrice
      local total=quote and quote.totalPrice or unit*qty
      Say("购买成功："..ItemName(id).." ×"..qty.."，单价 "..Money(unit).."，总价 "..Money(total).."。")
      Reset()
    end
  elseif event=="COMMODITY_PURCHASED" then
    local id,qty=...
    if candidate and id==candidate.itemID and (state=="BUYING" or state=="CONFIRMING") then
      qty=tonumber(qty) or candidate.quantity
      local unit=quote and quote.unitPrice or candidate.listedUnitPrice
      local total=quote and quote.totalPrice or unit*qty
      Say("购买成功："..ItemName(id).." ×"..qty.."，单价 "..Money(unit).."，总价 "..Money(total).."。")
      Reset()
    end
  elseif event=="COMMODITY_PURCHASE_FAILED" then
    if candidate then Reset("购买失败或商品已被抢先买走。本次结束，不会重试。") end
  elseif event=="AUCTION_HOUSE_SHOW_ERROR" then
    if state~="IDLE" then Reset("拍卖行返回错误，本次结束。") end
  end
end)
ADDON:SetScript("OnUpdate",function()
  local f=GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
  local typing=f and f.IsObjectType and f:IsObjectType("EditBox")
  Bind(ahIsOpen and not typing)
  if state~="IDLE" and stateStarted>0 and GetTime()-stateStarted>8 then
    if state=="BUYING" and C_AuctionHouse and C_AuctionHouse.CancelCommoditiesPurchase then pcall(C_AuctionHouse.CancelCommoditiesPurchase) end
    Reset("等待服务器响应超时，本次结束，不会自动重试。")
  end
end)
SLASH_AHLS1="/ahsniper"
SlashCmdList.AHLS=function(msg)
  local cmd=(msg or ""):lower():match("^%s*(.-)%s*$")
  if cmd=="status" or cmd=="" then Say("最高单价："..Money(Cap()).."；状态："..state); return end
  if cmd=="reset" then Reset("已重置。"); return end
  if cmd=="debug" then
    local api=C_AuctionHouse
    local hasAPI=api and type(api.GetNumCommoditySearchResults)=="function" and type(api.GetCommoditySearchResultInfo)=="function" and type(api.StartCommoditiesPurchase)=="function" and type(api.ConfirmCommoditiesPurchase)=="function"
    Say("AH打开="..tostring(ahIsOpen).."；空格绑定状态="..tostring(bindingActive).."；Commodity API="..tostring(not not hasAPI).."；"..lastHotkey)
    return
  end
  Say("命令：/ahsniper status、/ahsniper reset、/ahsniper debug")
end
