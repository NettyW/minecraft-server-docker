scoreboard objectives add tab_tps dummy
scoreboard objectives add tab_tps_calc dummy
scoreboard objectives setdisplay list tab_tps
scoreboard players reset * tab_tps
scoreboard players set #window_ticks tab_tps_calc 0
scoreboard players set #ten tab_tps_calc 10
stopwatch create tab_tps:sample
