--- @class GLuaTest_RunnerHelpers
local Helpers = {
    caseId = 0,
    caseIdPrefix = "case_" .. os.time() .. "_",
}

--- @type fun(subject: any, ...: any): GLuaTest_Expect
local expect = include( "gluatest/expectations/expect.lua" )

--- @type GLuaTest_StubMaker
local stubMaker = include( "gluatest/stubs/stub_maker.lua" )

--- @type GLuaTest_ArgMatchers
local Arg = include( "gluatest/expectations/arg.lua" )

--- Gets a unique case ID
--- @return string
function Helpers.GetCaseID()
    Helpers.caseId = Helpers.caseId + 1
    return Helpers.caseIdPrefix .. Helpers.caseId
end

------------------
-- Cleanup stuff--
------------------

--- Makes a mocked hook library that will clean itself up after the test completes
function Helpers.makeHookTable()
    local trackedHooks = {}

    --- Wrapper over hook.Add that tracks the hooks added
    local hook_Add = function( event, name, func, ... )
        if not trackedHooks[event] then trackedHooks[event] = {} end
        table.insert( trackedHooks[event], name )

        if istable( func ) and func.IsStub then
            local givenStub = func
            func = function( ... )
                givenStub( ... )
            end
        end


        ---@diagnostic disable-next-line: redundant-parameter
        return _G.hook.Add( event, name, func, ... )
    end

    --- Cleans up all the hooks that were added
    local function cleanup()
        for event, names in pairs( trackedHooks ) do
            for _, name in ipairs( names ) do
                _G.hook.Remove( event, name )
            end
        end
    end

    local newHookTable = setmetatable( {}, {
        __index = function( _, key )
            if key == "Add" then
                return hook_Add
            end

            return rawget( _G.hook, key )
        end,

        __newindex = function( _, key, value )
            rawset( _G.hook, key, value )
        end
    } )

    return newHookTable, cleanup
end

local timerCount = 0
function Helpers.makeTimerTable()
    local timerNames = {}

    local timer_Create = function( identifier, delay, reps, func, ... )
        table.insert( timerNames, identifier )

        ---@diagnostic disable-next-line: redundant-parameter
        return timer.Create( identifier, delay, reps, func, ... )
    end

    local timer_Simple = function( delay, func )
        local name = "simple_timer_" .. timerCount
        timerCount = timerCount + 1

        timer_Create( name, delay, 1, func )
    end

    local function cleanup()
        for _, name in ipairs( timerNames ) do
            timer.Remove( name )
        end
    end

    return table.Inherit( { Create = timer_Create, Simple = timer_Simple }, timer ), cleanup
end

function Helpers.makeTestLibStubs()
    local testHook, hookCleanup = Helpers.makeHookTable()
    local testTimer, timerCleanup = Helpers.makeTimerTable()

    local testEnv = {
        hook = testHook,
        timer = testTimer
    }

    local function cleanup()
        hookCleanup()
        timerCleanup()
    end

    return testEnv, cleanup
end

--- Creates a new set of test tools (stubs, expectations, etc)
--- @return GLuaTest_TestTools tools The test tools
--- @return fun(): nil cleanup The cleanup function
function Helpers.makeTestTools()
    local stub, stubCleanup = stubMaker()

    --- @class GLuaTest_TestTools
    local tools = {
        stub = stub,
        expect = expect,
        Arg = Arg,
    }

    return tools, stubCleanup
end

--- Creates a new environment for a test to run in
--- @return table testEnv The test environment
--- @return (fun(): nil)[] cleanup The cleanup functions
function Helpers.makeTestEnv()
    local testEnv, envCleanup = Helpers.makeTestLibStubs()
    local testTools, toolsCleanup = Helpers.makeTestTools()

    local cleanup = {
        envCleanup,
        toolsCleanup
    }

    local meta = {
        __index = function( _, idx )
            return testEnv[idx] or _G[idx]
        end,
    }

    hook.Run( "GLuaTest_EnvCreated", testTools, meta, cleanup )

    local env = setmetatable( testTools, meta )
    return env, cleanup
end

--- @class GLuaTest_LocalVariable
--- @field name string
--- @field value string

--- Returns all locals from a given stack level
--- @param level number
--- @return GLuaTest_LocalVariable[]
function Helpers.getLocals( level )
    --- @type GLuaTest_LocalVariable[]
    local locals = {}
    local i = 1

    while true do
        local name, value = debug.getlocal( level, i )

        if name == nil then break end
        if name ~= "(*temporary)" then
            table.insert( locals, { name, value == nil and "nil" or value } )
        end
        i = i + 1
    end

    return locals
end

--- Navigates the stack to find the correct stack level and info to report error information
--- Finds nothing if the whole stack belongs to GLuaTest and its extensions
--- @return number? level The stack level
--- @return debuginfo? info The stack info
function Helpers.findStackInfo()
    -- Step up through the stacks to find the error we care about

    for stack = 1, 12 do
        local info = debug.getinfo( stack, "lnS" )
        if not info then break end

        local emptyName = #( info.namewhat or "" ) == 0
        local notGluatest = not string.match( info.short_src, "/lua/gluatest/" )

        if emptyName and notGluatest then
            return stack, info
        end
    end

    -- Functions we inject into the test env (like `when` and `skip`) have no anonymous frame, so take the nearest frame outside of GLuaTest
    for stack = 1, 12 do
        local info = debug.getinfo( stack, "lnS" )
        if not info then break end

        local isLua = info.what ~= "C"
        local notGluatest = not string.match( info.short_src, "/lua/gluatest/" )

        if isLua and notGluatest then
            return stack, info
        end
    end
end

--- Splits the location that Lua puts at the start of an error from its message
--- @param err string For example, "root/file/name.lua:420: attempt to index nil value 'blah'"
--- @return string message
--- @return string? sourceFile
--- @return number? lineNumber
function Helpers.splitErrorLocation( err )
    local sourceFile, lineNumber, message = string.match( err, "^([^\n]-):(%d+): (.*)$" )
    if not sourceFile then return err end

    return message, sourceFile, tonumber( lineNumber )
end

--- @class GLuaTest_FailCallbackInfo
--- @field reason string The error message
--- @field sourceFile? string The file the error occurred in
--- @field lineNumber? number The line number the error occurred on
--- @field locals? GLuaTest_LocalVariable[] The local variables at the time of the error

--- A callback for when a test fails in xpcall
--- @param reason string
--- @return GLuaTest_FailCallbackInfo
function Helpers.FailCallback( reason )
    if reason == "" then
        error( "Received empty error reason in failCallback- ignoring " )
    end

    local message, sourceFile, lineNumber = Helpers.splitErrorLocation( reason )
    local expectationMessage = string.match( message, "^Expectation Failed: (.*)$" )
    local cleanReason = expectationMessage or ( "Unhandled: " .. message )

    local level, info = Helpers.findStackInfo()
    if not level or not info then
        return {
            reason = cleanReason,
            sourceFile = sourceFile,
            lineNumber = lineNumber
        }
    end

    local locals = Helpers.getLocals( level )

    return {
        reason = cleanReason,
        sourceFile = info.short_src ~= "[C]" and info.short_src, -- Inside loggger.lua ->  ResultLogger.LogTestFailureDetails it will fallback to the origin of the case function that failed.
        lineNumber = info.currentline,
        locals = locals
    }
end

--- Creates a new environment for a test to run in
--- @param done fun(): nil The function called by the test to signal completion
--- @param fail fun( reason: string ): nil The function called by the test to signal failure
--- @param onFailedExpectation fun( errInfo: GLuaTest_FailCallbackInfo ): nil The function called when an expectation fails
--- @return table testEnv The test environment
--- @return (fun(): nil)[] cleanup The cleanup functions
function Helpers.MakeAsyncEnv( done, fail, onFailedExpectation )
    -- TODO: How can we make Stubs safer in Async environments?
    local stub, stubCleanup = stubMaker()
    local testEnv, envCleanup = Helpers.makeTestLibStubs()

    --- Functions that clean up all actions taken by the test
    local cleanup = {
        envCleanup,
        stubCleanup
    }

    --- @class GLuaTest_AsyncEnv
    local asyncEnv = {
        -- We manually catch expectation errors here in case
        -- they're called in an async function
        expect = function( ... )
            local built = expect( ... )

            local function wrapExpected( expectations )
                local expected = expectations.expected
                local recordedFailure = false

                expectations.expected = function( ... )
                    if recordedFailure then return end

                    local stack = debug.getinfo( 3, "lnS" )
                    local locals = Helpers.getLocals( 4 )

                    local _, errInfo = xpcall( expected, Helpers.FailCallback, ... )
                    assert( errInfo )

                    local final = {
                        reason = errInfo.reason,
                        sourceFile = stack.short_src,
                        lineNumber = stack.currentline,
                        locals = locals
                    }

                    onFailedExpectation( final --[[@as GLuaTest_FailCallbackInfo]] )

                    recordedFailure = true
                end
            end

            wrapExpected( built.to )
            wrapExpected( built.notTo )

            return built
        end,

        done = done,
        fail = fail,
        stub = stub,
        Arg = Arg,
    }

    local meta = {
        __index = function( _, idx )
            return testEnv[idx] or _G[idx]
        end
    }

    hook.Run( "GLuaTest_AsyncEnvCreated", asyncEnv, meta, cleanup )

    local env = setmetatable( asyncEnv, meta )
    return env, cleanup
end

--- Runs a lifecycle hook (beforeAll, afterEach, cleanup, etc.)
--- @param func? fun( state: table ): nil
--- @param state table
--- @return GLuaTest_FailCallbackInfo? failure The failure info if the hook errored
function Helpers.RunHook( func, state )
    if not func then return end

    local success, errInfo = xpcall( func, Helpers.FailCallback, state )
    if success then return end

    return errInfo
end

--- Runs a function with a given environment, and cleans up after
--- @param defaultEnv table
--- @param before? fun( state: GLuaTest_TestState ): nil The function to run before the test
--- @param func fun( state: GLuaTest_TestState ): nil The test function to run
--- @param state GLuaTest_TestState The state to pass to the test
--- @return GLuaTest_CaseRunResult The result of the test
function Helpers.SafeRunWithEnv( defaultEnv, before, func, state )
    local testEnv, cleanupFuncs = Helpers.makeTestEnv()
    local ranExpect = false

    local ogExpect = testEnv.expect
    testEnv.expect = function( ... )
        ranExpect = true
        testEnv.expect = ogExpect
        return ogExpect( ... )
    end

    -- Before
    local success, output = true, nil
    if before then
        setfenv( before, testEnv )
        success, output = xpcall( before, Helpers.FailCallback, state )
        setfenv( before, defaultEnv )
    end

    -- Run
    if success then
        setfenv( func, testEnv )
        success, output = xpcall( func, Helpers.FailCallback, state )
        setfenv( func, defaultEnv )
    end

    -- Cleanup
    for _, cleanup in ipairs( cleanupFuncs ) do
        cleanup()
    end

    if success then
        -- If it succeeded but never ran `expect`, it's an empty test
        if not ranExpect then
            local empty = { result = "empty" } --[[@as GLuaTest_CaseEmpty]]
            return empty
        end

        local successful = { result = "success" } --[[@as GLuaTest_CaseSuccess]]
        return successful
    end

    -- Test failure
    local errInfo = output --[[@as GLuaTest_FailCallbackInfo]]
    local failure = { result = "failure", errInfo = errInfo } --[[@as GLuaTest_CaseFailure]]

    return failure
end

--- Creates a new test state
--- The state is unique to each case, but has a group-level passthrough
--- @return GLuaTest_TestState
function Helpers.CreateCaseState( testGroupState )
    local state = {}
    local meta = {
        __index = function( self, idx )
            if testGroupState[idx] ~= nil then
                return testGroupState[idx]
            end

            local val = rawget( self, idx )
            if val ~= nil then
                return val
            end
        end
    }

    hook.Run( "GLuaTest_CaseStateCreated", state, meta, testGroupState )

    return setmetatable( state, meta )
end

return Helpers
