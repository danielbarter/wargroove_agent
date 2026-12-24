local Scenarios = {}

local function objective(id,condition,parameters,action)
    return {id=id,enabled=true,players={1,1},recurring='oncePerPlayer',
        conditions={{id=condition,enabled=true,parameters=parameters}},
        actions={{id=action,enabled=true,parameters={'current'}}}}
end

-- Original geometric test fixture, parameterized by seed. The simulator also
-- accepts complete tactical snapshots captured from a user's installed game.
function Scenarios.training(seed)
    seed=seed or 1
    local width,height=13,9
    local terrain={}
    for i=1,width*height do terrain[i]='plains' end
    local function tile(x,y,name) terrain[y*width+x+1]=name end
    local n=seed%2147483647
    for y=1,3 do
        for x=3,9 do
            n=(n*48271)%2147483647
            if n%5==0 then tile(x,y,'forest'); tile(width-x-1,height-y-1,'forest') end
        end
    end
    for x=0,width-1 do tile(x,4,'road') end
    local units={}
    local function add(owner,class,x,y)
        tile(x,y,'plains')
        units[#units+1]={id=#units+1,playerId=owner,unitClassId=class,pos={x=x,y=y,facing=owner==1 and 3 or 1},health=100}
    end
    local function pair(class,x,y) add(0,class,x,y); add(1,class,width-x-1,height-y-1) end
    pair('hq',0,0); pair('barracks',1,1); pair('city',0,2); pair('commander_mercia',2,2); pair('soldier',3,3); pair('soldier',1,3)
    add(-1,'city',4,1); add(-1,'city',8,7); add(-1,'city',5,4); add(-1,'city',7,4); add(-1,'city',6,2); add(-1,'city',6,6)
    return {width=width,height=height,terrain=terrain,units=units,players={{id=0,team=0,money=400},{id=1,team=1,money=400}},
        triggers={
            objective('no_units','unit_presence',{'current','0','0','*unit_structure','-1'},'eliminate'),
            objective('lost_commander','unit_lost',{'*commander','current','-1'},'eliminate'),
            objective('lost_hq','unit_lost',{'hq','current','-1'},'eliminate'),
            objective('last_team','number_of_opponents',{'current','0','0'},'victory'),
        },
        currentPlayer=0,turn=1,seed=seed,rngEnabled=false,fog=false}
end

return Scenarios
