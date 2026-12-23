-- Small JSON codec for traces and standalone state snapshots. Lua 5.3+ only.
local Json = {null={}}
local escapes = {['"']='\\"',['\\']='\\\\',['\b']='\\b',['\f']='\\f',['\n']='\\n',['\r']='\\r',['\t']='\\t'}
local function quote(text)
    return '"' .. text:gsub('[%z\1-\31\\"]',function(c) return escapes[c] or string.format('\\u%04x',c:byte()) end) .. '"'
end

function Json.encode(value)
    if value==Json.null or value==nil then return 'null' end
    local kind=type(value)
    if kind=='string' then return quote(value) end
    if kind=='boolean' then return tostring(value) end
    if kind=='number' then assert(value==value and math.abs(value)<math.huge,'Invalid JSON number'); return tostring(value) end
    assert(kind=='table','Cannot encode '..kind)
    local count,array=0,true
    for key in pairs(value) do
        count=count+1
        if type(key)~='number' or key<1 or key%1~=0 then array=false end
    end
    local parts={}
    if array and count==#value then
        for i=1,#value do parts[i]=Json.encode(value[i]) end
        return '['..table.concat(parts,',')..']'
    end
    local keys={}
    for key in pairs(value) do keys[#keys+1]=key end
    table.sort(keys,function(a,b) return tostring(a)<tostring(b) end)
    for _,key in ipairs(keys) do parts[#parts+1]=quote(tostring(key))..':'..Json.encode(value[key]) end
    return '{'..table.concat(parts,',')..'}'
end

function Json.decode(source)
    local i,n=1,#source
    local parse
    local function whitespace() local _,last=source:find('^%s*',i); i=last+1 end
    local function expect(c)
        whitespace(); assert(source:sub(i,i)==c,'Expected '..c..' at byte '..i); i=i+1
    end
    local function stringValue()
        expect('"')
        local pieces={}
        local mapping={['"']='"',['\\']='\\',['/']='/',b='\b',f='\f',n='\n',r='\r',t='\t'}
        while i<=n do
            local c=source:sub(i,i); i=i+1
            if c=='"' then return table.concat(pieces) end
            if c=='\\' then
                c=source:sub(i,i); i=i+1
                if c=='u' then
                    local code=assert(tonumber(source:sub(i,i+3),16),'Invalid unicode escape'); i=i+4
                    if code>=0xd800 and code<=0xdbff then
                        assert(source:sub(i,i+1)=='\\u','Missing low surrogate'); i=i+2
                        local low=assert(tonumber(source:sub(i,i+3),16)); i=i+4
                        assert(low>=0xdc00 and low<=0xdfff,'Invalid low surrogate')
                        code=0x10000+(code-0xd800)*1024+low-0xdc00
                    end
                    pieces[#pieces+1]=utf8.char(code)
                else pieces[#pieces+1]=assert(mapping[c],'Invalid escape') end
            else pieces[#pieces+1]=c end
        end
        error('Unterminated JSON string')
    end
    function parse()
        whitespace(); local c=source:sub(i,i)
        if c=='"' then return stringValue() end
        if c=='[' then
            i=i+1; local array={}; whitespace()
            if source:sub(i,i)==']' then i=i+1; return array end
            while true do
                array[#array+1]=parse(); whitespace()
                if source:sub(i,i)==']' then i=i+1; return array end
                expect(',')
            end
        end
        if c=='{' then
            i=i+1; local object={}; whitespace()
            if source:sub(i,i)=='}' then i=i+1; return object end
            while true do
                local key=stringValue(); expect(':'); object[key]=parse(); whitespace()
                if source:sub(i,i)=='}' then i=i+1; return object end
                expect(',')
            end
        end
        for _,literal in ipairs({'true','false','null'}) do
            if source:sub(i,i+#literal-1)==literal then
                i=i+#literal
                if literal=='null' then return Json.null end
                return literal=='true'
            end
        end
        local first,last=source:find('^-?%d+%.?%d*[eE]?[%+%-]?%d*',i)
        assert(first,'Invalid JSON value at byte '..i)
        local value=assert(tonumber(source:sub(first,last)),'Invalid JSON number'); i=last+1; return value
    end
    local result=parse(); whitespace(); assert(i>n,'Trailing JSON input at byte '..i); return result
end

return Json
