-- Pilot options: a list of settings that each take one of a fixed set of
-- choices (see data/options.lua). Holds the current selection, steps through
-- choices for the setup screen, and converts to and from the text that is saved
-- between runs. No file access here; callers pass the text in and out.

local options = {}

local Options = {}
Options.__index = Options

local function index_of(definition, choice_id)
  for index, choice in ipairs(definition.choices) do
    if choice.id == choice_id then
      return index
    end
  end
  return nil
end

local function check_definition(position, definition)
  local where = ('options: definition %d'):format(position)
  if type(definition.key) ~= 'string' or not definition.key:match('^[%w_]+$') then
    error(where .. ' needs a key of letters, digits and underscores', 0)
  end
  if type(definition.label) ~= 'string' then
    error(("%s ('%s') needs a label"):format(where, definition.key), 0)
  end
  if type(definition.choices) ~= 'table' or #definition.choices == 0 then
    error(("%s ('%s') needs at least one choice"):format(where, definition.key), 0)
  end
  for index, choice in ipairs(definition.choices) do
    if type(choice.id) ~= 'string' or not choice.id:match('^[%w_]+$') or type(choice.label) ~= 'string' then
      error(("%s ('%s') choice %d needs an id and a label"):format(where, definition.key, index), 0)
    end
  end
  if not index_of(definition, definition.default) then
    error(("%s ('%s') default '%s' is not one of its choices"):format(
      where, definition.key, tostring(definition.default)), 0)
  end
end

-- definitions: array of { key, label, default, choices = { { id, label, ... } } }.
function options.new(definitions)
  local self = setmetatable({ definitions = definitions, by_key = {}, selected = {} }, Options)
  for position, definition in ipairs(definitions) do
    check_definition(position, definition)
    if self.by_key[definition.key] then
      error(("options: duplicate key '%s'"):format(definition.key), 0)
    end
    self.by_key[definition.key] = definition
    self.selected[definition.key] = index_of(definition, definition.default)
  end
  return self
end

local function definition_for(self, key)
  local definition = self.by_key[key]
  if not definition then
    error(("options: unknown option '%s'"):format(tostring(key)), 3)
  end
  return definition
end

-- The active choice table of an option.
function Options:choice(key)
  local definition = definition_for(self, key)
  return definition.choices[self.selected[key]]
end

function Options:set(key, choice_id)
  local definition = definition_for(self, key)
  local index = index_of(definition, choice_id)
  if not index then
    error(("options: '%s' is not a choice of '%s'"):format(tostring(choice_id), key), 2)
  end
  self.selected[key] = index
end

-- Moves an option to its next (step = 1) or previous (step = -1) choice,
-- wrapping around. Returns the newly active choice.
function Options:cycle(key, step)
  local definition = definition_for(self, key)
  local count = #definition.choices
  self.selected[key] = (self.selected[key] - 1 + step) % count + 1
  return definition.choices[self.selected[key]]
end

-- Text form for saving: one 'key=choice_id' line per option, in definition order.
function Options:encode()
  local lines = {}
  for index, definition in ipairs(self.definitions) do
    lines[index] = ('%s=%s'):format(definition.key, self:choice(definition.key).id)
  end
  return table.concat(lines, '\n') .. '\n'
end

-- Applies saved text. Lines naming an option or choice that no longer exists
-- are skipped and reported, so an old save never blocks startup. Returns the
-- list of problems (empty when everything applied).
function Options:decode(text)
  local problems = {}
  for line in text:gmatch('[^\r\n]+') do
    local key, choice_id = line:match('^([%w_]+)=([%w_]+)$')
    local definition = key and self.by_key[key]
    if not key then
      problems[#problems + 1] = ("unreadable line '%s'"):format(line)
    elseif not definition then
      problems[#problems + 1] = ("unknown option '%s'"):format(key)
    elseif not index_of(definition, choice_id) then
      problems[#problems + 1] = ("unknown choice '%s' for option '%s'"):format(choice_id, key)
    else
      self.selected[key] = index_of(definition, choice_id)
    end
  end
  return problems
end

return options
