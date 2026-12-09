execute store result score #elapsed_ms tab_tps_calc run stopwatch query tab_tps:sample 1000
scoreboard players set #window_ticks tab_tps_calc 0
execute unless score #elapsed_ms tab_tps_calc matches 1.. run return 0

# Compute 100 ticks per elapsed second and round to the nearest tenth.
scoreboard players set #fraction tab_tps_calc 10000000
scoreboard players operation #fraction tab_tps_calc /= #elapsed_ms tab_tps_calc
scoreboard players add #fraction tab_tps_calc 5
scoreboard players operation #fraction tab_tps_calc /= #ten tab_tps_calc
scoreboard players operation #whole tab_tps_calc = #fraction tab_tps_calc
scoreboard players operation #whole tab_tps_calc /= #ten tab_tps_calc
scoreboard players operation #fraction tab_tps_calc %= #ten tab_tps_calc

# The list slot displays scores for online players. Use just one row for the server-wide value.
scoreboard objectives modify tab_tps numberformat fixed {text:"TPS ",color:"gray",extra:[{score:{name:"#whole",objective:"tab_tps_calc"}},{text:"."},{score:{name:"#fraction",objective:"tab_tps_calc"}}]}
execute if entity @a[gamemode=!spectator,scores={tab_tps=0}] run return 0
scoreboard players reset * tab_tps
scoreboard players set @a[gamemode=!spectator,limit=1,sort=arbitrary] tab_tps 0
