local SHORT_HOOK_TIMEOUT = 0.1
local PAST_SHORT_HOOK_TIMEOUT = 0.3

--- Runs a group through a real TestGroupRunner and collects what it reports
--- @param group table
--- @param onFinished? fun(): nil Called once the group is complete
local function runGroup( group, onFinished )
    local run = { results = {}, finished = false }

    local testRunner = {
        AddResult = function( _, result )
            table.insert( run.results, result )
        end
    }

    local groupRunner = GLuaTest.TestGroupRunner( testRunner, group )
    groupRunner:Run( function()
        run.finished = true
        if onFinished then onFinished() end
    end )

    return run
end

--- Makes a hook that yields, and records its coroutine so the test can resume it
--- @param afterResume? fun(): nil Runs inside the hook once it has been resumed
local function makeYieldingHook( afterResume )
    local yieldingHook = { finished = false }

    yieldingHook.func = function()
        yieldingHook.coroutine = coroutine.running()
        coroutine.yield()

        if afterResume then afterResume() end
        yieldingHook.finished = true
    end

    yieldingHook.resume = function()
        coroutine.resume( yieldingHook.coroutine )
    end

    return yieldingHook
end

local function makeRecordingCase()
    local recordingCase = { ran = false }

    recordingCase.case = {
        name = "case",
        func = function()
            recordingCase.ran = true
            recordingCase.coroutine = coroutine.running()
        end
    }

    return recordingCase
end

return {
    groupName = "Waiting hooks",

    beforeAll = function( state )
        local beforeAllCoroutine = coroutine.running()
        timer.Simple( 0, function()
            coroutine.resume( beforeAllCoroutine )
        end )

        coroutine.yield()
        state.waitedInBeforeAll = true
    end,

    cases = {
        {
            name = "The beforeAll of this group waited before its cases started",
            func = function( state )
                expect( state.waitedInBeforeAll ).to.beTrue()
            end
        },

        {
            name = "A beforeAll that yields holds the cases until it is resumed",
            async = true,
            timeout = 2,
            func = function()
                local recordingCase = makeRecordingCase()
                local beforeAll = makeYieldingHook()
                local run

                run = runGroup( {
                    beforeAll = beforeAll.func,
                    cases = { recordingCase.case }
                }, function()
                    expect( recordingCase.ran ).to.beTrue()
                    expect( #run.results ).to.equal( 1 )
                    done()
                end )

                expect( recordingCase.ran ).to.beFalse()
                expect( run.finished ).to.beFalse()

                beforeAll.resume()
            end
        },

        {
            name = "An afterAll that yields holds the group until it is resumed",
            async = true,
            timeout = 2,
            func = function()
                local recordingCase = makeRecordingCase()
                local afterAll = makeYieldingHook()
                local run

                run = runGroup( {
                    afterAll = afterAll.func,
                    cases = { recordingCase.case }
                }, function()
                    expect( #run.results ).to.equal( 1 )
                    done()
                end )

                expect( recordingCase.ran ).to.beTrue()
                expect( run.finished ).to.beFalse()

                afterAll.resume()
            end
        },

        {
            name = "The cases do not run inside the coroutine of a beforeAll that yielded",
            async = true,
            timeout = 2,
            func = function()
                local recordingCase = makeRecordingCase()
                local beforeAll = makeYieldingHook()

                runGroup( {
                    beforeAll = beforeAll.func,
                    cases = { recordingCase.case }
                }, function()
                    expect( recordingCase.ran ).to.beTrue()
                    expect( recordingCase.coroutine ).toNot.equal( beforeAll.coroutine )
                    done()
                end )

                beforeAll.resume()
            end
        },

        {
            name = "A beforeAll that is never resumed times out, skips its cases, and still runs afterAll",
            async = true,
            timeout = 2,
            func = function()
                local recordingCase = makeRecordingCase()
                local afterAll = stub()
                local beforeAll = makeYieldingHook()
                local run

                run = runGroup( {
                    hookTimeout = SHORT_HOOK_TIMEOUT,
                    beforeAll = beforeAll.func,
                    afterAll = afterAll,
                    cases = { recordingCase.case }
                }, function()
                    expect( #run.results ).to.equal( 1 )
                    expect( run.results[1].case.name ).to.equal( "beforeAll" )
                    expect( run.results[1].success ).to.beFalse()
                    expect( run.results[1].errInfo.reason ).to.equal( "Timeout" )
                    expect( recordingCase.ran ).to.beFalse()
                    expect( afterAll ).was.called()
                    done()
                end )
            end
        },

        {
            name = "An afterAll that is never resumed times out and the group still finishes",
            async = true,
            timeout = 2,
            func = function()
                local recordingCase = makeRecordingCase()
                local afterAll = makeYieldingHook()
                local run

                run = runGroup( {
                    hookTimeout = SHORT_HOOK_TIMEOUT,
                    afterAll = afterAll.func,
                    cases = { recordingCase.case }
                }, function()
                    expect( #run.results ).to.equal( 2 )
                    expect( run.results[2].case.name ).to.equal( "afterAll" )
                    expect( run.results[2].errInfo.reason ).to.equal( "Timeout" )
                    done()
                end )
            end
        },

        {
            name = "A beforeAll that is resumed and then waits again still times out",
            async = true,
            timeout = 2,
            func = function()
                local beforeAllCoroutine
                local run

                run = runGroup( {
                    hookTimeout = SHORT_HOOK_TIMEOUT,
                    beforeAll = function()
                        beforeAllCoroutine = coroutine.running()
                        coroutine.yield()
                        coroutine.yield()
                    end,
                    cases = { { name = "case", func = function() end } }
                }, function()
                    expect( run.results[1].case.name ).to.equal( "beforeAll" )
                    expect( run.results[1].errInfo.reason ).to.equal( "Timeout" )
                    done()
                end )

                coroutine.resume( beforeAllCoroutine )
            end
        },

        {
            name = "A beforeAll that is resumed after it timed out still runs, and is not reported a second time",
            async = true,
            timeout = 2,
            func = function()
                local beforeAll = makeYieldingHook()
                local run

                run = runGroup( {
                    hookTimeout = SHORT_HOOK_TIMEOUT,
                    beforeAll = beforeAll.func,
                    cases = { { name = "case", func = function() end } }
                }, function()
                    beforeAll.resume()

                    expect( beforeAll.finished ).to.beTrue()
                    expect( #run.results ).to.equal( 1 )
                    done()
                end )
            end
        },

        {
            name = "A beforeAll that finishes in time is not reported again when its timeout passes",
            async = true,
            timeout = 2,
            func = function()
                local beforeAll = makeYieldingHook()

                local run = runGroup( {
                    hookTimeout = SHORT_HOOK_TIMEOUT,
                    beforeAll = beforeAll.func,
                    cases = { { name = "case", func = function() end } }
                } )

                beforeAll.resume()

                timer.Simple( PAST_SHORT_HOOK_TIMEOUT, function()
                    expect( run.finished ).to.beTrue()
                    expect( #run.results ).to.equal( 1 )
                    expect( run.results[1].case.name ).to.equal( "case" )
                    done()
                end )
            end
        },

        {
            name = "A timed out beforeAll is reported with the hook itself, so the logger can show where it is defined",
            async = true,
            timeout = 2,
            func = function()
                local beforeAll = makeYieldingHook()
                local run

                run = runGroup( {
                    hookTimeout = SHORT_HOOK_TIMEOUT,
                    beforeAll = beforeAll.func,
                    cases = { { name = "case", func = function() end } }
                }, function()
                    expect( run.results[1].case.func ).to.equal( beforeAll.func )
                    done()
                end )
            end
        },

        {
            name = "A timed out callable table is reported with a function the logger can locate",
            async = true,
            timeout = 2,
            func = function()
                local beforeAll = setmetatable( {}, { __call = function() coroutine.yield() end } )
                local run

                run = runGroup( {
                    hookTimeout = SHORT_HOOK_TIMEOUT,
                    beforeAll = beforeAll,
                    cases = { { name = "case", func = function() end } }
                }, function()
                    expect( run.results[1].errInfo.reason ).to.equal( "Timeout" )
                    expect( run.results[1].case.func ).to.beA( "function" )
                    done()
                end )
            end
        },

        {
            name = "A hookTimeout that is not a number falls back to the default",
            async = true,
            timeout = 2,
            func = function()
                local beforeAll = makeYieldingHook()
                local run

                run = runGroup( {
                    hookTimeout = "soon",
                    beforeAll = beforeAll.func,
                    cases = { { name = "case", func = function() end } }
                }, function()
                    expect( run.results[1].errInfo ).to.beNil()
                    done()
                end )

                beforeAll.resume()
            end
        },

        {
            name = "A beforeAll that errors after yielding fails the group and skips its cases",
            async = true,
            timeout = 2,
            func = function()
                local recordingCase = makeRecordingCase()
                local beforeAll = makeYieldingHook( function() error( "hook failure" ) end )
                local run

                run = runGroup( {
                    beforeAll = beforeAll.func,
                    cases = { recordingCase.case }
                }, function()
                    expect( #run.results ).to.equal( 1 )
                    expect( run.results[1].case.name ).to.equal( "beforeAll" )
                    expect( run.results[1].success ).to.beFalse()
                    expect( recordingCase.ran ).to.beFalse()
                    done()
                end )

                beforeAll.resume()
            end
        },

        {
            name = "An afterAll that errors after yielding is reported and the group still finishes",
            async = true,
            timeout = 2,
            func = function()
                local afterAll = makeYieldingHook( function() error( "hook failure" ) end )
                local run

                run = runGroup( {
                    afterAll = afterAll.func,
                    cases = { { name = "case", func = function() end } }
                }, function()
                    expect( #run.results ).to.equal( 2 )
                    expect( run.results[2].case.name ).to.equal( "afterAll" )
                    expect( run.results[2].success ).to.beFalse()
                    done()
                end )

                afterAll.resume()
            end
        }
    }
}
