# The first tick starts the stopwatch. The 101st tick finishes a 100-tick interval.
execute if score #window_ticks tab_tps_calc matches 100 run function tab_tps:sample
execute if score #window_ticks tab_tps_calc matches 0 run stopwatch restart tab_tps:sample
scoreboard players add #window_ticks tab_tps_calc 1
