local isfunction = isfunction

--- @type GLuaTest_RunnerHelpers
local Helpers = include( "gluatest/runner/helpers.lua" )

--- case.when should be/evaluate to `true` if the test should run (may also be a table of values that are/evaluate to `true`)
--- case.skip should evaluate to `true` if the test should be skipped
--- (case.skip takes precedence over case.when)
--- (passing this a nil value will not skip the test - we can't know if that means the value wasn't provided, or if it was provided and nil)
--- @param case GLuaTest_RunnableTestCase
--- @return boolean Whether the test should be skipped (true for yes, false for no)
local function checkShouldSkip( case )
    -- skip
    local skip = case.skip
    if skip == true then return true end
    if skip and isfunction( skip ) then
        return skip() == true
    end

    -- when
    local condition = case.when
    if condition == nil then return false end
    if condition == false then return true end

    local conditions = istable( condition ) and condition or { condition }

    for _, cond in ipairs( conditions --[[ @as (boolean | GLuaTest_WhenFunction)[] ]] ) do
        if cond == false then return true end

        -- Function conditions are expected to return true
        if isfunction( cond ) and cond() ~= true then
            return true
        end
    end

    return false
end

--- @param TestGroupRunner GLuaTest_TestGroupRunner
--- @param case GLuaTest_RunnableTestCase
--- @return GLuaTest_TestCaseRunner
function GLuaTest.TestCaseRunner( TestGroupRunner, case )
    local group = assert( TestGroupRunner.group ) --[[@as GLuaTest_TestGroup]]

    local defaultEnv = getfenv( 1 )

    --- @class GLuaTest_TestCaseRunner
    local TCR = {}

    --- The test case that this runner is Running
    --- @type GLuaTest_RunnableTestCase
    TCR.case = case

    --- Checks if the given test case can/should be run
    function TCR:CanRun()
        local shouldSkip = checkShouldSkip( case )
        if shouldSkip then
            TestGroupRunner:SetSkipped( case )
            return false
        end

        local canRun = hook.Run( "GLuaTest_CanRunTestCase", TestGroupRunner.group, case )
        if canRun == nil then canRun = true end
        if not canRun then return false end

        -- Tests in the wrong realm will be hidden from output
        local shared = case.shared
        local clientside = case.clientside
        local serverside = not case.clientside
        local correctRealm = shared or ( clientside and CLIENT ) or ( serverside and SERVER )
        if not correctRealm then return false end

        return true
    end

    --- Run the case synchronously
    --- @param cb fun(): nil The function to run once the test is complete
    function TCR:RunSync( cb )
        local beforeFunc = group.beforeEach
        local caseResult = Helpers.SafeRunWithEnv( defaultEnv, beforeFunc, case.func, case.state )

        local cleanupFailure = Helpers.RunHook( case.cleanup, case.state )
        local afterEachFailure = Helpers.RunHook( group.afterEach, case.state )
        local hookFailure = cleanupFailure or afterEachFailure

        if caseResult.result == "failure" then
            local errInfo = caseResult.errInfo
            TestGroupRunner:SetFailed( case, errInfo )
        elseif hookFailure then
            TestGroupRunner:SetFailed( case, hookFailure )
        elseif caseResult.result == "empty" then
            TestGroupRunner:SetEmpty( case )
        elseif caseResult.result == "success" then
            TestGroupRunner:SetSucceeded( case )
        end

        cb()
    end

    --- Run the case asynchronously
    --- @param cb fun(): nil The function to run once the test is complete
    function TCR:RunAsync( cb )
        local isDone = false
        local failureRecorded = false

        local function recordFailure( errInfo )
            if failureRecorded then return end

            failureRecorded = true
            TestGroupRunner:SetFailed( case, errInfo )
        end

        local asyncCleanup = function()
            ErrorNoHaltWithStack( "Running an empty Async Cleanup func" )
        end

        --- @param succeeded? boolean Whether the test finished without a failure being recorded
        local function testComplete( succeeded )
            isDone = true

            timer.Remove( "GLuaTest_AsyncTimeout_" .. case.id )
            setfenv( case.func, defaultEnv )

            local cleanupFailure = Helpers.RunHook( case.cleanup, case.state )
            local afterEachFailure = Helpers.RunHook( group.afterEach, case.state )
            local hookFailure = cleanupFailure or afterEachFailure

            if succeeded and hookFailure then
                TestGroupRunner:SetFailed( case, hookFailure )
            elseif succeeded then
                TestGroupRunner:SetSucceeded( case )
            end

            asyncCleanup()
            cb()
        end

        --- Call to manually mark the test as done
        --- (injected into the test's environment)
        local function done()
            if isDone then return end

            testComplete( not failureRecorded )
        end

        --- Call to manually fail the test
        --- (injected into the test's environment)
        --- @param reason? string
        local function fail( reason )
            if isDone then return end

            recordFailure( { reason = reason or "fail() called" } )
            testComplete()
        end

        --- Received an expectation failure
        --- We will record it here, but still expect them
        --- to call done().
        ---
        --- This will only be called once, even though many
        --- expectations may fail.
        --- @param errInfo GLuaTest_FailCallbackInfo
        local function onFailedExpectation( errInfo )
            if isDone then return end
            recordFailure( errInfo )
        end

        local asyncEnv, asyncCleanupFuncs = Helpers.MakeAsyncEnv( done, fail, onFailedExpectation )
        asyncCleanup = function()
            for _, func in ipairs( asyncCleanupFuncs ) do
                func()
            end
        end

        local beforeEach = group.beforeEach
        if beforeEach then
            setfenv( beforeEach, asyncEnv )
            local beforeEachFailure = Helpers.RunHook( beforeEach, case.state )
            setfenv( beforeEach, defaultEnv )

            if isDone then return end
            if beforeEachFailure then
                recordFailure( beforeEachFailure )
                testComplete()

                return
            end
        end

        local function setTimedOut()
            if isDone then return end
            if not failureRecorded then
                TestGroupRunner:SetTimedOut( case )
            end
            testComplete()
        end

        -- If the test ran successfully, start the case-specific timeout timer
        local timeout = case.timeout or 5
        timer.Create( "GLuaTest_AsyncTimeout_" .. case.id, timeout, 1, setTimedOut )

        setfenv( case.func, asyncEnv )
        local success, errInfo = xpcall( case.func, Helpers.FailCallback, case.state )

        -- If the test failed while calling it
        -- (Async expectation failures handled in asyncEnv.expect)
        -- (Async unhandled failures handled with timeouts)
        if not success and not isDone then
            recordFailure( errInfo )
            testComplete()

            return
        end
    end

    --- Run the test case
    --- @param cb fun(): nil The function to run once the test is complete
    function TCR:Run( cb )
        if not self:CanRun() then
            return cb()
        end

        local func = case.async and self.RunAsync or self.RunSync

        if case.coroutine then
            func = coroutine.wrap( func )
        end

        func( self, cb )
    end

    return TCR
end
