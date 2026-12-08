local function load_modules()
  local ns = {}
  for _, path in ipairs({
    "Core/Constants",
    "Core/Locale",
    "Core/Validate",
    "Domain/PermissionService",
    "Domain/RosterService",
    "Domain/RecipeService",
    "Domain/EventModel",
    "Domain/EventService",
    "Domain/ReportService",
  }) do
    assert(loadfile("NrageAssistant/" .. path .. ".lua"))("NrageAssistant", ns)
  end
  return ns
end

local ns = load_modules()
local Report = ns.ReportService

local function event(id, status, startAt, attendance)
  return {
    eventId = id,
    title = "Raid " .. id,
    status = status,
    startAt = startAt,
    attendance = attendance or {},
    assignments = {},
  }
end

local function records(states)
  local result = {}
  for key, state in pairs(states) do
    result[key] = { state = state }
  end
  return result
end

describe("ReportService.Attendance", function()
  it("counts present, late and left early as attended, and absent as missed", function()
    local rows, held = Report.Attendance({
      a = event("a", "closed", 1, records({ ["Ann-Realm"] = "present", ["Bob-Realm"] = "absent" })),
      b = event("b", "closed", 2, records({ ["Ann-Realm"] = "late", ["Bob-Realm"] = "leftEarly" })),
      c = event("c", "open", 3, records({ ["Ann-Realm"] = "absent", ["Bob-Realm"] = "present" })),
    })
    assert.are.equal(3, held)
    assert.are.equal(2, #rows)

    local by = {}
    for _, row in ipairs(rows) do
      by[row.characterKey] = row
    end
    assert.are.equal(2, by["Ann-Realm"].attended)
    assert.are.equal(3, by["Ann-Realm"].outcomes)
    assert.are.near(2 / 3, by["Ann-Realm"].rate, 0.0001)
    assert.are.equal(2, by["Bob-Realm"].attended)
    assert.are.equal(3, by["Bob-Realm"].outcomes)
  end)

  it("keeps unknown, invited, confirmed and excused out of the rate", function()
    local rows = Report.Attendance({
      a = event("a", "closed", 1, records({ ["Ann-Realm"] = "present" })),
      b = event("b", "closed", 2, records({ ["Ann-Realm"] = "unknown" })),
      c = event("c", "closed", 3, records({ ["Ann-Realm"] = "invited" })),
      d = event("d", "closed", 4, records({ ["Ann-Realm"] = "confirmed" })),
      e = event("e", "closed", 5, records({ ["Ann-Realm"] = "excused" })),
    })
    assert.are.equal(1, rows[1].attended)
    assert.are.equal(1, rows[1].outcomes)
    assert.are.equal(1, rows[1].rate)
    assert.are.equal(4, rows[1].other)
  end)

  it("gives no rate, and sorts last, when nobody has a definite outcome", function()
    local rows = Report.Attendance({
      a = event("a", "closed", 1, records({ ["Zed-Realm"] = "present", ["Mia-Realm"] = "unknown" })),
    })
    assert.are.equal("Zed-Realm", rows[1].characterKey)
    assert.are.equal("Mia-Realm", rows[2].characterKey)
    assert.is_nil(rows[2].rate)
  end)

  it("ignores planned and cancelled events", function()
    local rows, held = Report.Attendance({
      a = event("a", "planned", 1, records({ ["Ann-Realm"] = "present" })),
      b = event("b", "cancelled", 2, records({ ["Ann-Realm"] = "absent" })),
    })
    assert.are.equal(0, held)
    assert.are.same({}, rows)
  end)

  it("sorts by rate, then by name", function()
    local rows = Report.Attendance({
      a = event(
        "a",
        "closed",
        1,
        records({
          ["Bob-Realm"] = "present",
          ["Ann-Realm"] = "present",
          ["Cid-Realm"] = "absent",
        })
      ),
    })
    assert.are.same({ "Ann-Realm", "Bob-Realm", "Cid-Realm" }, {
      rows[1].characterKey,
      rows[2].characterKey,
      rows[3].characterKey,
    })
  end)
end)

describe("ReportService.DescribeAttendance", function()
  it("shows the rate with its denominator and every state", function()
    local rows, held = Report.Attendance({
      a = event("a", "closed", 1, records({ ["Ann-Realm"] = "present" })),
      b = event("b", "closed", 2, records({ ["Ann-Realm"] = "late" })),
      c = event("c", "closed", 3, records({ ["Ann-Realm"] = "absent" })),
      d = event("d", "closed", 4, records({ ["Ann-Realm"] = "excused" })),
    })
    local lines = Report.DescribeAttendance(rows, held)
    assert.are.equal("Attendance over 4 event(s) held:", lines[1])
    assert.are.equal("  Ann-Realm: 2/3 (67%) - present 1, late 1, absent 1, excused 1", lines[2])
  end)

  it("says so when nothing was recorded", function()
    assert.is_truthy(Report.DescribeAttendance({}, 0)[1]:find("No events held yet", 1, true))
    assert.is_truthy(Report.DescribeAttendance({}, 2)[1]:find("no attendance recorded", 1, true))
  end)

  it("does not turn a missing outcome into a percentage", function()
    local rows, held = Report.Attendance({ a = event("a", "closed", 1, records({ ["Mia-Realm"] = "unknown" })) })
    local lines = Report.DescribeAttendance(rows, held)
    assert.are.equal("  Mia-Realm: no outcome recorded - unknown 1", lines[2])
  end)
end)
