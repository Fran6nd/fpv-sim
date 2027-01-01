-- In-app setup screen logic: a cursor over the pilot options, with keys to move
-- it and change the highlighted option. Produces text lines; drawing them is
-- the HUD's job.

local setup_menu = {}

local Menu = {}
Menu.__index = Menu

function setup_menu.new(options)
  return setmetatable({ options = options, open = false, cursor = 1 }, Menu)
end

-- Opens or closes the screen. Returns true when this call closed it, which is
-- the moment to save the options.
function Menu:toggle()
  self.open = not self.open
  return not self.open
end

-- Handles a key while open. Returns the key of the option that changed, or nil.
function Menu:key(key)
  if not self.open then
    return nil
  end
  local definitions = self.options.definitions
  if key == 'up' then
    self.cursor = (self.cursor - 2) % #definitions + 1
  elseif key == 'down' then
    self.cursor = self.cursor % #definitions + 1
  elseif key == 'left' or key == 'right' then
    local option_key = definitions[self.cursor].key
    self.options:cycle(option_key, key == 'right' and 1 or -1)
    return option_key
  end
  return nil
end

-- Calls emit(text) for each line of the screen, top to bottom.
function Menu:each_line(emit)
  emit('SETUP')
  emit('')
  for index, definition in ipairs(self.options.definitions) do
    local marker = index == self.cursor and '>' or ' '
    emit(('%s %s:  < %s >'):format(marker, definition.label, self.options:choice(definition.key).label))
  end
  emit('')
  emit('up/down select    left/right change    tab close')
end

return setup_menu
