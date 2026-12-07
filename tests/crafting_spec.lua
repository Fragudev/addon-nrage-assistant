local ns = {}
for _, path in ipairs({
  "Core/Constants",
  "Core/Platform",
  "Core/Locale",
  "Core/Validate",
  "Core/Store",
  "Domain/EventModel",
  "Domain/PermissionService",
  "Domain/CraftModel",
  "Domain/CraftService",
  "Sync/Protocol",
  "Sync/SyncRules",
  "Sync/CraftSync",
}) do
  assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
end

local Model, Protocol, Sync = ns.CraftModel, ns.Protocol, ns.CraftSync

local function peer(name, clock, db)
  local sends = {}
  local serial = 0
  local service = ns.CraftService.New({
    data = ns.Store.GetCrafting(db or ns.Store.Load({})),
    own = function()
      return name
    end,
    now = function()
      return clock.now
    end,
    newId = function()
      serial = serial + 1
      return "request-" .. serial
    end,
    knows = function(who, prof, recipe)
      return (who == "Ann" or who == "Ben") and prof == 171 and recipe == 23
    end,
    knowsProfession = function(who, profession)
      return (who == "Ann" or who == "Ben") and profession == 171
    end,
    knowsItem = function(who, _, item)
      return who == "Ann" and item == 9
    end,
    send = function(kind, payload)
      sends[#sends + 1] = Protocol.Build(kind, payload, "wire-" .. #sends)
    end,
    changed = function() end,
  })
  return service, sends
end

local function deliver(service, message, sender, history)
  local clean = assert(Protocol.Validate(message))
  return Sync.Receive({
    craftService = service,
    roleOf = function(who)
      return ({ Ann = "member", Ben = "member", Owner = "alter", Leader = "gm" })[who]
    end,
    now = service.now,
    craftExpectedUntil = 5000,
  }, clean, sender, history)
end

describe("Guild crafting", function()
  local clock, owner, ann, ben, buyer, crafter, other
  local id = "request-1"

  before_each(function()
    clock = { now = 1000 }
    owner, buyer = peer("Owner", clock)
    ann, crafter = peer("Ann", clock)
    ben, other = peer("Ben", clock)
  end)

  local function assign(fields)
    assert.is_true(owner:Create(fields or { prof = 171, recipe = 23, qty = 4, item = { id = 9 } }))
    assert.is_true(deliver(ann, buyer[1], "Owner"))
    assert.is_true(ann:Act("Owner", id, 1, "offer"))
    assert.is_true(deliver(owner, crafter[1], "Ann"))
    assert.is_true(owner:Update(id, "assign", 1, "Ann"))
    assert.is_true(deliver(ann, buyer[2], "Owner"))
  end

  it("accepts only one assignment and awards once after both characters approve the exact delivery", function()
    assign()
    assert.is_true(deliver(ben, buyer[1], "Owner"))
    assert.is_true(ben:Act("Owner", id, 1, "offer"))
    assert.is_false(deliver(owner, other[1], "Ben"))
    assert.is_false(owner:Update(id, "assign", 1, "Ben"))
    assert.is_false(owner:Update(id, "confirm", 2))
    assert.is_false(ann:Act("Owner", id, 2, "deliver", { id = 10 }, 55))
    assert.is_true(ann:Act("Owner", id, 2, "deliver", { id = 9 }, 55))
    assert.is_false(deliver(owner, crafter[2], "Ben"))
    assert.is_true(deliver(owner, crafter[2], "Ann"))
    assert.are.same({}, Model.Ranking(owner.data.requests, owner.data.actions))
    assert.is_true(owner:Update(id, "confirm", 2))
    assert.is_false(owner:Update(id, "confirm", 2))
    assert.are.same(
      { { player = "Ann", points = 220, count = 1, lastAt = 1000 } },
      Model.Ranking(owner.data.requests, owner.data.actions)
    )

    assert.is_true(deliver(ben, buyer[3], "Owner"))
    assert.are.same({}, Model.Ranking(ben.data.requests, ben.data.actions))
    assert.is_true(deliver(ben, crafter[2], "Ann"))
    assert.are.same(
      Model.Ranking(owner.data.requests, owner.data.actions),
      Model.Ranking(ben.data.requests, ben.data.actions)
    )
    assert.is_false(deliver(ben, crafter[2], "Ann"))
    assert.is_false(deliver(ben, buyer[2], "Owner"))
  end)

  it("keeps an optional note on the manufacturer's offer", function()
    assert.is_true(owner:Create({ name = "Custom potion", prof = 171, qty = 1 }))
    assert.is_true(deliver(ann, buyer[1], "Owner"))
    assert.is_true(ann:Act("Owner", id, 1, "offer", nil, nil, "I can make this today"))
    local offer = ann.data.actions[Model.ActionKey({ owner = "Owner", id = id, actor = "Ann", kind = "offer" })]
    assert.are.equal("I can make this today", offer.note)
    assert.is_nil(Model.Action({
      id = id,
      owner = "Owner",
      actor = "Ann",
      rev = 1,
      kind = "deliver",
      note = "not allowed here",
      item = { id = 9 },
      level = 5,
      qty = 1,
    }))
  end)

  it("requires a concrete item for a name-only request and invalidates a rejected proposal", function()
    assign({ name = "My potion", prof = 171, qty = 10 })
    assert.is_false(ann:Act("Owner", id, 2, "deliver"))
    assert.is_true(ann:Act("Owner", id, 2, "deliver", { id = 50 }, 5))
    assert.is_true(deliver(owner, crafter[2], "Ann"))
    assert.is_true(owner:Update(id, "reject", 2))
    assert.is_false(owner:Update(id, "confirm", 3))
    assert.is_true(deliver(ann, buyer[3], "Owner"))
    assert.is_true(ann:Act("Owner", id, 3, "deliver", { id = 47 }, 5))
    assert.is_true(deliver(owner, crafter[3], "Ann"))
    assert.is_true(owner:Update(id, "confirm", 3))
    assert.are.equal(47, owner:Get("Owner", id).delivery.item.id)
    assert.are.equal(50, Model.Ranking(owner.data.requests, owner.data.actions)[1].points)
  end)

  it("returns an assignment to requested and independently expires requests across a reload", function()
    assign({ prof = 171, recipe = 23, qty = 1, expiresAt = 1010 })
    assert.is_true(ann:Act("Owner", id, 2, "release"))
    assert.is_true(deliver(owner, crafter[2], "Ann"))
    assert.are.equal("requested", owner:Get("Owner", id).state)
    local db = ns.Store.Load({ global = { crafting = owner.data } })
    local restored = peer("Owner", clock, db)
    clock.now = 1010
    assert.are.equal("expired", Model.State(restored:Get("Owner", id), clock.now))
    assert.is_false(restored:Update(id, "cancel", 3))
    assert.is_false(deliver(restored, crafter[1], "Ann"))
  end)

  it("cancels an active request after seven days without a revision", function()
    assert.is_true(owner:Create({ name = "Stale potion", prof = 171, qty = 1 }))
    clock.now = 1000 + Model.INACTIVITY_SECONDS
    assert.is_true(owner:CancelInactive())
    assert.are.equal("cancelled", owner:Get("Owner", id).state)
    assert.is_false(owner:Update(id, "confirm", 2))
    assert.is_true(deliver(ann, buyer[2], "Owner"))
    assert.are.equal("cancelled", ann:Get("Owner", id).state)
  end)

  it("rejects an explicit expiry beyond seven days", function()
    assert.is_nil(Model.Request({
      id = id,
      owner = "Owner",
      rev = 1,
      createdAt = 1000,
      updatedAt = 1000,
      state = "requested",
      name = "Too late potion",
      qty = 1,
      expiresAt = 1000 + Model.MAX_EXPIRY_SECONDS + 1,
    }))
  end)

  it("rejects malformed, unauthorized and untrusted relay data while accepting an old hello", function()
    assert.is_nil(Protocol.Validate(Protocol.Build("CRAFT_REQUEST", { qty = -2 }, "wire")))
    assert.is_nil(Protocol.Validate(Protocol.Build("CRAFT_SYNC_DATA", { rows = { {} } }, "wire")))
    assert.is_table(Protocol.Validate({ v = 1, m = 0, t = "HELLO", p = { version = "old" }, id = "old" }))
    assert.is_true(owner:Create({ name = "Unidentified item", qty = 1 }))
    assert.is_false(deliver(ann, buyer[1], "Stranger"))
    assert.is_false(deliver(ann, buyer[1], "Ben"))
    local page = Protocol.Build("CRAFT_SYNC_DATA", { rows = { { request = buyer[1].p } } }, "history")
    assert.is_false(deliver(ann, page, "Ben", true))
    assert.is_false(deliver(ann, page, "Leader"))
    assert.is_true(deliver(ann, page, "Leader", true))
    assert.are.equal("Unidentified item", ann:Get("Owner", id).name)
  end)

  it("cancels from the assigned crafter even with a delivery awaiting acceptance", function()
    assign()
    assert.is_true(ann:Act("Owner", id, 2, "deliver", { id = 9 }, 12))
    assert.is_true(deliver(owner, crafter[2], "Ann"))
    assert.is_true(ann:Act("Owner", id, 2, "cancel"))
    assert.is_true(deliver(owner, crafter[3], "Ann"))
    assert.are.equal("cancelled", owner:Get("Owner", id).state)
    assert.is_false(owner:Update(id, "confirm", 2))
    assert.are.same({}, Model.Ranking(owner.data.requests, owner.data.actions))
    owner:PruneActions()
    assert.are.same({}, owner.data.actions)
  end)

  it("counts completed history only when the matching crafter evidence also arrives", function()
    assign()
    assert.is_true(ann:Act("Owner", id, 2, "deliver", { id = 9 }, 12))
    assert.is_true(deliver(owner, crafter[2], "Ann"))
    assert.is_true(owner:Update(id, "confirm", 2))
    local page = Protocol.Build(
      "CRAFT_SYNC_DATA",
      { rows = {
        { action = crafter[2].p },
        { request = buyer[3].p },
      } },
      "history"
    )
    assert.is_true(deliver(ben, page, "Leader", true))
    assert.are.equal(48, Model.Ranking(ben.data.requests, ben.data.actions)[1].points)
  end)
end)

describe("Crafting item links", function()
  it("preserves item identity and bonuses while ignoring link context", function()
    local a = ns.Platform.ParseCraftItemLink("|cffaabbcc|Hitem:9:0:0:0:0:0:-4:120:60:8:0:0:1:123|h[Item]|h|r")
    local b = ns.Platform.ParseCraftItemLink("|Hitem:9:8:0:0:0:0:-4:520:50:7:0:0:1:123|h[Objeto]|h")
    assert.are.same(a, b)
    assert.are.equal("item:9:0:0:0:0:0:-4:0:0:0:0:0:1:123", ns.Platform.CraftItemLink(a))
    assert.is_false(Model.Matches(a, { id = 9, variant = "0" }))
    assert.is_true(Model.Matches({ id = 9 }, a))
    assert.is_nil(ns.Platform.ParseCraftItemLink("|Hspell:9|h[Spell]|h"))
  end)

  it("uses level five for loaded items with no usable level and waits for uncached items", function()
    local prior, itemApi = _G.GetItemInfo, _G.C_Item
    _G.C_Item = nil
    _G.GetItemInfo = function(id)
      if id == 9 then
        return "Potion", nil, 1, 0
      end
    end
    local name, level = ns.Platform.CraftItemDetails({ id = 9 })
    local missing = ns.Platform.CraftItemDetails({ id = 10 })
    _G.GetItemInfo, _G.C_Item = prior, itemApi
    assert.are.equal("Potion", name)
    assert.are.equal(5, level)
    assert.is_nil(missing)
  end)
end)
