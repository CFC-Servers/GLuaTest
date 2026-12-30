local Helpers = include( "gluatest/runner/helpers.lua" )

local extensionPath = "addons/example/lua/gluatest/extensions/example.lua"
local testPath = "lua/tests/example/test.lua"

--- Compiles code that looks like it came from the given file, and gives it access to the Helpers
--- @param path string
--- @param code string
local function compileAs( path, code )
    local func = assert( CompileString( code, path ) )
    return setfenv( func, setmetatable( { Helpers = Helpers }, { __index = _G } ) )
end

--- Runs the function with nothing else on the stack
--- @param func function
local function runAlone( func )
    return coroutine.wrap( func )()
end

return {
    groupName = "FailCallback",

    cases = {
        {
            name = "Reports the failing line of a test",
            func = function()
                local failure = runAlone( compileAs( testPath, [[
                    local failure = Helpers.RunHook( function()
                        error( "test failure" )
                    end, {} )

                    return failure
                ]] ) )

                expect( failure.sourceFile ).to.equal( testPath )
                expect( failure.lineNumber ).to.equal( 2 )
                expect( failure.reason ).to.equal( "Unhandled: test failure" )
            end
        },

        {
            name = "Reports the line of the test when an extension function fails",
            func = function()
                local extensionFunc = compileAs( extensionPath, [[
                    error( "extension failure" )
                ]] )

                local test = compileAs( testPath, [[
                    local extensionFunc = ...

                    local failure = Helpers.RunHook( function()
                        extensionFunc()
                    end, {} )

                    return failure
                ]] )

                local failure = runAlone( function()
                    local result = test( extensionFunc )
                    return result
                end )

                expect( failure.sourceFile ).to.equal( testPath )
                expect( failure.lineNumber ).to.equal( 4 )
                expect( failure.reason ).to.equal( "Unhandled: extension failure" )
            end
        },

        {
            name = "Reports the line of the extension when no test is on the stack",
            func = function()
                local failure = runAlone( compileAs( extensionPath, [[
                    local failure = Helpers.RunHook( function()
                        error( "extension failure" )
                    end, {} )

                    return failure
                ]] ) )

                expect( failure.sourceFile ).to.equal( extensionPath )
                expect( failure.lineNumber ).to.equal( 2 )
                expect( failure.reason ).to.equal( "Unhandled: extension failure" )
            end
        },

        {
            name = "Reports the original line when an extension rethrows an error from a test",
            func = function()
                local test = compileAs( testPath, [[

                    error( "test failure" )
                ]] )

                local extension = compileAs( extensionPath, [[
                    local test = ...

                    local failure = Helpers.RunHook( function()
                        local _, err = pcall( test )
                        error( err, 0 )
                    end, {} )

                    return failure
                ]] )

                local failure = coroutine.wrap( extension )( test )

                expect( failure.sourceFile ).to.equal( testPath )
                expect( failure.lineNumber ).to.equal( 2 )
                expect( failure.reason ).to.equal( "Unhandled: test failure" )
            end
        },

        {
            name = "Reports the message of a failed expectation",
            func = function()
                local failure = runAlone( compileAs( testPath, [[
                    local failure = Helpers.RunHook( function()
                        error( "Expectation Failed: expected this: to be that" )
                    end, {} )

                    return failure
                ]] ) )

                expect( failure.reason ).to.equal( "expected this: to be that" )
            end
        },

        {
            name = "Reports no line when neither the stack nor the error has one",
            func = function()
                local failure = runAlone( compileAs( extensionPath, [[
                    local failure = Helpers.RunHook( function()
                        error( "extension: failure", 0 )
                    end, {} )

                    return failure
                ]] ) )

                expect( failure.sourceFile ).to.beNil()
                expect( failure.lineNumber ).to.beNil()
                expect( failure.reason ).to.equal( "Unhandled: extension: failure" )
            end
        }
    }
}
