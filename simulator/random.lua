-- Native random queries use the public XXH64 algorithm over input:seed,
-- followed by MT19937 initialized with the two 32-bit words of the digest.
-- The final uint32 is normalized and returned as a single-precision float.
-- Verified against controlled native probes with signed and unsigned seeds.
local Random={}
local P1=0x9e3779b185ebca87
local P2=0xc2b2ae3d27d4eb4f
local P3=0x165667b19e3779f9
local P4=0x85ebca77c2b2ae63
local P5=0x27d4eb2f165667c5
local MASK=0xffffffff

local function rotate(value,bits)
    return (value<<bits)|(value>>(64-bits))
end

local function round(accumulator,lane)
    return rotate(accumulator+lane*P2,31)*P1
end

function Random.hash(input)
    local size=#input
    local index=1
    local hash
    if size>=32 then
        local a,b,c,d=P1+P2,P2,0,-P1
        while index+31<=size do
            local w,x,y,z
            w,x,y,z,index=string.unpack('<I8I8I8I8',input,index)
            a,b,c,d=round(a,w),round(b,x),round(c,y),round(d,z)
        end
        hash=rotate(a,1)+rotate(b,7)+rotate(c,12)+rotate(d,18)
        for _,lane in ipairs({a,b,c,d}) do
            hash=(hash~round(0,lane))*P1+P4
        end
    else
        hash=P5
    end
    hash=hash+size
    while index+7<=size do
        local lane
        lane,index=string.unpack('<I8',input,index)
        hash=rotate(hash~round(0,lane),27)*P1+P4
    end
    if index+3<=size then
        local lane
        lane,index=string.unpack('<I4',input,index)
        hash=rotate(hash~(lane*P1),23)*P2+P3
    end
    while index<=size do
        hash=rotate(hash~(input:byte(index)*P5),11)*P1
        index=index+1
    end
    hash=(hash~(hash>>33))*P2
    hash=(hash~(hash>>29))*P3
    return hash~(hash>>32)
end

-- Standard MT19937 init_by_array and the first tempered output.
local function firstMersenneTwister(low,high)
    local state={[0]=19650218}
    for i=1,623 do
        local previous=state[i-1]
        state[i]=(1812433253*(previous~(previous>>30))+i)&MASK
    end
    local key={[0]=low,[1]=high}
    local i,j=1,0
    for _=1,624 do
        local previous=state[i-1]
        state[i]=((state[i]~((previous~(previous>>30))*1664525))+key[j]+j)&MASK
        i=i+1
        j=(j+1)%2
        if i==624 then state[0]=state[623]; i=1 end
    end
    for _=1,623 do
        local previous=state[i-1]
        state[i]=((state[i]~((previous~(previous>>30))*1566083941))-i)&MASK
        i=i+1
        if i==624 then state[0]=state[623]; i=1 end
    end
    state[0]=0x80000000
    local y=(state[0]&0x80000000)|(state[1]&0x7fffffff)
    y=state[397]~(y>>1)~((y&1)==1 and 0x9908b0df or 0)
    y=y~(y>>11)
    y=y~((y<<7)&0x9d2c5680)
    y=y~((y<<15)&0xefc60000)
    return (y~(y>>18))&MASK
end

function Random.value(seed,input)
    local signed=seed&MASK
    if signed>=0x80000000 then signed=signed-0x100000000 end
    local digest=Random.hash(input..':'..string.format('%d',signed))
    local value=firstMersenneTwister(digest&MASK,digest>>32)/4294967296
    return (string.unpack('f',string.pack('f',value)))
end

return Random
