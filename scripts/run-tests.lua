-- Starts the busted test runner under the interpreter that executes this file.
-- Used by scripts/test.sh so the specs always run on LuaJIT, whatever
-- interpreter the `busted` launcher on the PATH was installed for.

require('busted.runner')({ standalone = false })
