execute if entity @a run return run function tab_tps:tick_online
execute if score #window_ticks tab_tps_calc matches 0 run return 0
scoreboard players reset * tab_tps
scoreboard players set #window_ticks tab_tps_calc 0
