--- @class GLuaTest_Loader
local Loader = {}

--- If the file has clientside cases, send it to the client
--- @param filePath string
--- @param cases GLuaTest_TestCase[]
function Loader.checkSendToClients( filePath, cases )
    if not SERVER then return end
    if not GLuaTest.RunClientsideConVar:GetBool() then return end

    for _, case in ipairs( cases ) do
        if case.clientside or case.shared then
            return AddCSLuaFile( filePath )
        end
    end
end

--- Given a full path to a test file or directory, return the project name (the folder under tests/ it exists within)
--- @param dir string The full path to the test file or directory
--- @return string
function Loader.getProjectName( dir )
    return string.match( dir, "tests/(.*)/.*$" )
end

--- Returns a simple error table for when a file fails to load
--- @param reason string
--- @param filePath string
--- @return table
function Loader.simpleError( reason, filePath )
    reason = tostring( reason or "file did not return a test group" )
    local linePrefixStart = string.find( reason, ":%d+:" )
    if linePrefixStart then reason = string.sub( reason, linePrefixStart + 1 ) end

    return {
        reason = reason,
        sourceFile = filePath,
        lineNumber = -1,
        locals = {}
    }
end

--- @param group GLuaTest_RunnableTestGroup
--- @param terms string[] Lowercase terms
local function groupMatchesAnyTerm( group, terms )
    local path = ( group.project or "" ) .. "/" .. ( group.fileName or "" )
    local searchable = string.lower( path .. "\n" .. ( group.groupName or "" ) )

    for _, term in ipairs( terms ) do
        if string.find( searchable, term, 1, true ) then return true end
    end

    return false
end

--- Keeps the test groups whose path or group name contains any of the given terms
--- @param testGroups GLuaTest_RunnableTestGroup[]
--- @param filter string Space-separated, case-insensitive terms. An empty filter keeps every group
--- @return GLuaTest_RunnableTestGroup[]
function Loader.filterTestGroups( testGroups, filter )
    local terms = {}
    for term in string.gmatch( string.lower( filter ), "[^%s\"]+" ) do
        table.insert( terms, term )
    end

    if #terms == 0 then return testGroups end

    local matching = {}
    for _, group in ipairs( testGroups ) do
        if groupMatchesAnyTerm( group, terms ) then
            table.insert( matching, group )
        end
    end

    return matching
end

--- Given a directory and a file name, try to load the file as a TestGroup and build a RunnableTestGroup from it
--- @param dir string The directory the file is in
--- @param fileName string The name of the file
--- @param groups GLuaTest_RunnableTestGroup[]
function Loader.processFile( dir, fileName, groups )
    if not string.EndsWith( fileName, ".lua" ) then return end

    local filePath = dir .. "/" .. fileName
    local success, result = pcall( function( givenFilePath )
        local fileContent = file.Read( givenFilePath, "LUA" )
        if not fileContent then
            return Loader.simpleError( "Unable to read file: " .. givenFilePath, givenFilePath )
        end

        local compiled = CompileString( fileContent, "lua/" .. givenFilePath, false )

        if not isfunction( compiled ) then
            return Loader.simpleError( compiled --[[@as string]], givenFilePath )
        end

        return compiled()
    end, filePath )

    success = success and istable( result ) and not result.sourceFile

    local fileOutput
    if success then
        fileOutput = result
    else
        fileOutput = {
            includeError = istable( result ) and result or Loader.simpleError( result --[[@as string]], filePath ),
            groupName = fileName,
            cases = {}
        }
    end

    if not fileOutput.cases then
        print( "GLuaTest: File " .. filePath .. " did not have a 'cases' field - ignoring" )
        return
    end

    local testGroup = fileOutput --[[@as GLuaTest_TestGroup]]

    if SERVER and success then Loader.checkSendToClients( filePath, testGroup.cases ) end

    --- @type GLuaTest_RunnableTestGroup
    local group = {
        cases = testGroup.cases,
        groupName = testGroup.groupName,
        beforeAll = testGroup.beforeAll,
        beforeEach = testGroup.beforeEach,
        afterAll = testGroup.afterAll,
        afterEach = testGroup.afterEach,

        fileName = fileName,
        project = Loader.getProjectName( filePath ),
        includeError = fileOutput.includeError,
    }

    hook.Run( "GLuaTest_TestGroupLoaded", group, testGroup )

    table.insert( groups, group )
end


--- Given a directory, recursively search for test files and load them into the given tests table
--- @param dir string The directory to search in
--- @param tests? GLuaTest_RunnableTestGroup[]
function Loader.getTestsInDir( dir, tests )
    if not tests then tests = {} end
    local files, dirs = file.Find( dir .. "/*", "LUA" )

    for _, fileName in ipairs( files ) do
        Loader.processFile( dir, fileName, tests )
    end

    for _, dirName in ipairs( dirs ) do
        local newDir = dir .. "/" .. dirName
        Loader.getTestsInDir( newDir, tests )
    end

    return tests
end

--- Loads all lua files in the given directory
--- @param dir string
function Loader.loadExtensions( dir )
    local files = file.Find( dir .. "/*.lua", "LUA" )

    for _, fileName in ipairs( files ) do
        local filePath = dir .. "/" .. fileName
        print( "[GLuaTest] Loading extension: " .. filePath )
        include( filePath )
    end
end

return Loader
