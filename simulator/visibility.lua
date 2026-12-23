local Util=require 'simulator.util'

local Visibility={}

local function unobstructed(game,origin,target)
    local dx,dy=target.x-origin.x,target.y-origin.y
    local steps=math.max(math.abs(dx),math.abs(dy))
    for i=1,steps-1 do
        local x=origin.x+dx*i/steps
        local y=origin.y+dy*i/steps
        -- At an exact tile boundary, either of the two adjacent sightlines
        -- can reveal the destination. This matches the native fog probes.
        local a={x=math.floor(x+0.5),y=math.floor(y+0.5)}
        local b={x=math.ceil(x-0.5),y=math.ceil(y-0.5)}
        if game:terrainAt(a).visionBlocking and game:terrainAt(b).visionBlocking then return false end
    end
    return true
end

function Visibility.forPlayer(game,player)
    local visible={}
    for _,unit in pairs(game.units) do
        if unit.health>0 and not unit.inTransport and game:allies(player,unit.playerId) and game:inBounds(unit.pos) then
            local class=game:unitClass(unit)
            local origin=unit.pos
            local radius=(class.sightRange or 0)+(game:terrainAt(origin).sightBonus or 0)
            local over=class.canSeeOverTerrain==true
            for dy=-radius,radius do
                for dx=-(radius-math.abs(dy)),radius-math.abs(dy) do
                    local pos={x=origin.x+dx,y=origin.y+dy}
                    if game:inBounds(pos) then
                        local terrain=game:terrainAt(pos)
                        local distance=math.abs(dx)+math.abs(dy)
                        if (over or distance<=1 or not terrain.fowCover) and (over or unobstructed(game,origin,pos)) then
                            visible[Util.key(pos,game.width)]=true
                        end
                    end
                end
            end
        end
    end
    return visible
end

return Visibility
