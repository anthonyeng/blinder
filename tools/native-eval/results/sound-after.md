| kind | n | alerted (hit) | weak hint only | missed | wrong-kind alerts | median time to alert |
|---|---|---|---|---|---|---|
| siren | 26 | 25 | 0 | 1 | 4 | 2.5 s |
| carHorn | 20 | 16 | 2 | 2 | 0 | 1.8 s |
| smokeAlarm | 6 | 6 | 0 | 0 | 0 | 2.5 s |
| reversing | 6 | 5 | 0 | 1 | 0 | 4.0 s |
| glassBreaking | 20 | 13 | 2 | 5 | 0 | 1.8 s |
| bicycleBell | 11 | 7 | 3 | 1 | 0 | 1.8 s |
| knocking | 20 | 20 | 0 | 0 | 0 | 1.8 s |
| doorbell | 14 | 7 | 1 | 6 | 3 | 1.8 s |
| dogBarking | 20 | 20 | 0 | 0 | 0 | 1.8 s |
| babyCrying | 20 | 18 | 2 | 0 | 0 | 1.8 s |
| negatives (speech, music, street…) | 107 | — | 12 files with a hint | — | 1 alerts in 1 files (20.6 min) | — |

Per file:

| file | expected | alerts | hints | first alert | peaks (kinds ≥ 0.2) | classifier top 3 |
|---|---|---|---|---|---|---|
| esc50_siren__1-31482-A-42.wav | siren | siren |  | 5.5 s | siren 0.95 | emergency_vehicle 0.95, owl_hoot 0.68, police_siren 0.68 |
| esc50_siren__1-31482-B-42.wav | siren | siren |  | 1.8 s | siren 0.99, carHorn 0.23 | emergency_vehicle 0.99, police_siren 0.95, siren 0.81 |
| esc50_siren__1-54084-A-42.wav | siren | siren | siren, carHorn | 2.5 s | siren 0.98, carHorn 0.38 | civil_defense_siren 0.98, foghorn 0.88, siren 0.83 |
| esc50_siren__1-76831-A-42.wav | siren | siren |  | 1.8 s | siren 0.99 | emergency_vehicle 0.99, police_siren 0.98, ambulance_siren 0.87 |
| esc50_siren__1-76831-B-42.wav | siren | siren |  | 2.5 s | siren 0.99, carHorn 0.26 | emergency_vehicle 0.99, ambulance_siren 0.97, police_siren 0.95 |
| esc50_siren__1-76831-C-42.wav | siren | siren | carHorn, siren | 1.8 s | siren 0.98, carHorn 0.4 | emergency_vehicle 0.98, police_siren 0.94, ambulance_siren 0.88 |
| esc50_siren__1-76831-D-42.wav | siren | siren | carHorn | 2.5 s | siren 0.99, carHorn 0.89 | emergency_vehicle 0.99, police_siren 0.93, car_horn 0.89 |
| esc50_siren__1-76831-E-42.wav | siren | siren | siren | 1.8 s | siren 0.99, carHorn 0.26 | emergency_vehicle 0.99, police_siren 0.97, ambulance_siren 0.91 |
| esc50_siren__2-43802-A-42.wav | siren | carHorn, siren | carHorn, siren | 2.5 s | siren 0.84, carHorn 0.71 | fire_engine_siren 0.84, emergency_vehicle 0.82, mosquito_buzz 0.75 |
| esc50_siren__2-43806-A-42.wav | siren | siren |  | 1.8 s | siren 0.96 | emergency_vehicle 0.96, police_siren 0.91, siren 0.59 |
| esc50_siren__2-70052-A-42.wav | siren | siren | carHorn | 1.8 s | siren 0.98, carHorn 0.37 | emergency_vehicle 0.98, police_siren 0.97, telephone 0.86 |
| esc50_siren__2-70052-B-42.wav | siren | siren |  | 2.5 s | siren 0.98 | emergency_vehicle 0.98, police_siren 0.90, ambulance_siren 0.83 |
| esc50_siren__2-70936-A-42.wav | siren | siren |  | 1.8 s | siren 0.98 | emergency_vehicle 0.98, police_siren 0.95, ambulance_siren 0.80 |
| esc50_siren__2-70938-A-42.wav | siren | siren |  | 1.8 s | siren 0.95 | emergency_vehicle 0.95, police_siren 0.92, siren 0.84 |
| esc50_siren__2-70939-A-42.wav | siren | siren |  | 1.8 s | siren 0.99 | emergency_vehicle 0.99, police_siren 0.92, ambulance_siren 0.91 |
| esc50_siren__2-72688-A-42.wav | siren | siren |  | 2.5 s | siren 1.0 | civil_defense_siren 1.00, siren 0.79, church_bell 0.62 |
| esc50_siren__3-51376-A-42.wav | siren | siren |  | 1.8 s | siren 1.0, carHorn 0.33 | civil_defense_siren 1.00, siren 0.87, foghorn 0.68 |
| esc50_siren__3-51731-A-42.wav | siren | siren |  | 2.5 s | siren 0.96, carHorn 0.21 | emergency_vehicle 0.96, ambulance_siren 0.89, fire_engine_siren 0.79 |
| esc50_siren__3-51731-B-42.wav | siren | carHorn, siren | carHorn, siren | 2.5 s | carHorn 0.97, siren 0.96 | air_horn 0.97, car_horn 0.97, emergency_vehicle 0.96 |
| esc50_siren__3-51909-A-42.wav | siren | siren |  | 2.5 s | siren 0.99, carHorn 0.26 | civil_defense_siren 0.99, foghorn 0.69, siren 0.67 |
| esc50_carHorn__1-17124-A-43.wav | carHorn |  | carHorn |  | carHorn 0.57 | car_horn 0.57, music 0.30, telephone 0.24 |
| esc50_carHorn__1-19026-A-43.wav | carHorn | carHorn |  | 1.0 s | carHorn 0.99 | car_horn 0.99, air_horn 0.71, music 0.59 |
| esc50_carHorn__1-24074-A-43.wav | carHorn | carHorn | siren | 2.5 s | carHorn 0.95, siren 0.36 | car_horn 0.95, air_horn 0.81, truck 0.51 |
| esc50_carHorn__1-24076-A-43.wav | carHorn | carHorn | siren, carHorn | 1.8 s | carHorn 0.99, siren 0.39 | car_horn 0.99, air_horn 0.99, truck 0.99 |
| esc50_carHorn__1-254507-A-43.wav | carHorn |  |  |  |  | cat_meow 0.92, insect 0.91, mosquito_buzz 0.87 |
| esc50_carHorn__1-26176-A-43.wav | carHorn | carHorn |  | 1.0 s | carHorn 0.96 | car_horn 0.96, telephone 0.44, air_horn 0.43 |
| esc50_carHorn__1-26177-A-43.wav | carHorn |  |  |  | carHorn 0.22 | music 0.70, mosquito_buzz 0.66, insect 0.58 |
| esc50_carHorn__1-28808-A-43.wav | carHorn | carHorn | siren, carHorn | 1.0 s | carHorn 0.99, siren 0.81 | car_horn 0.99, air_horn 0.94, truck 0.84 |
| esc50_carHorn__2-100648-A-43.wav | carHorn | carHorn | carHorn | 1.8 s | carHorn 1.0, smokeAlarm 0.2 | car_horn 1.00, truck 0.85, helicopter 0.72 |
| esc50_carHorn__2-125520-A-43.wav | carHorn | carHorn | carHorn | 1.0 s | carHorn 1.0 | car_horn 1.00, air_horn 0.88, truck 0.79 |
| esc50_carHorn__2-128465-A-43.wav | carHorn | carHorn | carHorn | 4.0 s | carHorn 0.91 | car_horn 0.91, bus 0.62, traffic_noise 0.51 |
| esc50_carHorn__2-128465-B-43.wav | carHorn | carHorn | smokeAlarm, carHorn | 1.8 s | carHorn 0.96, smokeAlarm 0.37 | car_horn 0.96, traffic_noise 0.68, truck 0.66 |
| esc50_carHorn__2-138465-A-43.wav | carHorn |  | carHorn |  | carHorn 0.35 | music 0.51, mosquito_buzz 0.38, car_horn 0.35 |
| esc50_carHorn__2-144137-A-43.wav | carHorn | carHorn |  | 1.8 s | carHorn 0.98 | car_horn 0.98, air_horn 0.88, truck 0.74 |
| esc50_carHorn__2-42101-A-43.wav | carHorn | carHorn |  | 1.8 s | carHorn 0.79 | foghorn 0.95, truck 0.83, car_horn 0.79 |
| esc50_carHorn__2-54086-A-43.wav | carHorn | carHorn | smokeAlarm | 1.8 s | carHorn 1.0, smokeAlarm 0.99 | car_horn 1.00, smoke_detector 0.99, air_horn 0.97 |
| esc50_carHorn__3-145577-A-43.wav | carHorn | carHorn |  | 1.8 s | carHorn 0.99 | car_horn 0.99, air_horn 0.58, truck 0.48 |
| esc50_carHorn__3-146697-A-43.wav | carHorn | carHorn |  | 1.8 s | carHorn 0.81 | car_horn 0.81, traffic_noise 0.74, bus 0.52 |
| esc50_carHorn__3-153057-A-43.wav | carHorn | carHorn |  | 1.8 s | carHorn 0.68 | car_horn 0.68, air_horn 0.67, music 0.44 |
| esc50_carHorn__3-155130-A-43.wav | carHorn | carHorn |  | 2.5 s | carHorn 1.0 | car_horn 1.00, air_horn 0.79, truck 0.63 |
| esc50_glassBreaking__1-20133-A-39.wav | glassBreaking |  | glassBreaking |  | glassBreaking 0.99 | glass_breaking 0.99, coin_dropping 0.99, engine_starting 0.93 |
| esc50_glassBreaking__1-84536-A-39.wav | glassBreaking | glassBreaking |  | 2.5 s | glassBreaking 1.0 | glass_breaking 1.00, glass_clink 0.61, insect 0.48 |
| esc50_glassBreaking__1-84704-A-39.wav | glassBreaking | glassBreaking |  | 1.8 s | glassBreaking 0.96 | glass_clink 0.97, glass_breaking 0.96, whoosh_swoosh_swish 0.64 |
| esc50_glassBreaking__1-84705-A-39.wav | glassBreaking |  | knocking |  | knocking 0.78 | hammer 0.98, knock 0.78, door 0.57 |
| esc50_glassBreaking__1-85168-A-39.wav | glassBreaking | glassBreaking |  | 1.0 s | glassBreaking 0.99 | glass_breaking 0.99, wood_cracking 0.98, glass_clink 0.98 |
| esc50_glassBreaking__1-85184-A-39.wav | glassBreaking |  | glassBreaking |  | glassBreaking 0.88 | mosquito_buzz 0.91, glass_breaking 0.88, glass_clink 0.86 |
| esc50_glassBreaking__1-88807-A-39.wav | glassBreaking |  |  |  | glassBreaking 0.32 | coin_dropping 0.84, glass_clink 0.84, click 0.39 |
| esc50_glassBreaking__1-977-A-39.wav | glassBreaking | glassBreaking | glassBreaking | 1.8 s | glassBreaking 1.0 | glass_breaking 1.00, glass_clink 0.99, wood_cracking 0.96 |
| esc50_glassBreaking__2-106881-A-39.wav | glassBreaking |  |  |  |  | wood_cracking 0.65, crumpling_crinkling 0.52, crushing 0.50 |
| esc50_glassBreaking__2-112213-A-39.wav | glassBreaking | glassBreaking |  | 1.0 s | glassBreaking 1.0 | glass_breaking 1.00, wood_cracking 1.00, glass_clink 0.97 |
| esc50_glassBreaking__2-112213-B-39.wav | glassBreaking | glassBreaking |  | 1.8 s | glassBreaking 1.0 | glass_breaking 1.00, wood_cracking 1.00, glass_clink 0.89 |
| esc50_glassBreaking__2-141563-A-39.wav | glassBreaking | glassBreaking | glassBreaking | 1.8 s | glassBreaking 1.0 | glass_breaking 1.00, music 0.90, glass_clink 0.66 |
| esc50_glassBreaking__2-173559-A-39.wav | glassBreaking | glassBreaking |  | 1.8 s | glassBreaking 1.0 | glass_breaking 1.00, glass_clink 0.97, wood_cracking 0.87 |
| esc50_glassBreaking__2-173607-A-39.wav | glassBreaking | glassBreaking | glassBreaking | 1.8 s | glassBreaking 0.97 | glass_breaking 0.97, glass_clink 0.91, coin_dropping 0.85 |
| esc50_glassBreaking__2-173618-A-39.wav | glassBreaking | glassBreaking |  | 1.8 s | glassBreaking 1.0 | glass_breaking 1.00, glass_clink 0.90, music 0.76 |
| esc50_glassBreaking__2-250710-A-39.wav | glassBreaking |  |  |  |  | glass_clink 0.97, hammer 0.77, tambourine 0.70 |
| esc50_glassBreaking__3-203371-A-39.wav | glassBreaking |  |  |  | glassBreaking 0.33 | insect 0.84, mosquito_buzz 0.79, fly_buzz 0.72 |
| esc50_glassBreaking__3-203373-A-39.wav | glassBreaking | glassBreaking |  | 1.0 s | glassBreaking 0.99 | glass_breaking 0.99, glass_clink 0.99, coin_dropping 0.80 |
| esc50_glassBreaking__3-203374-A-39.wav | glassBreaking | glassBreaking |  | 1.0 s | glassBreaking 0.99 | glass_breaking 0.99, glass_clink 0.99, wood_cracking 0.44 |
| esc50_glassBreaking__3-203375-A-39.wav | glassBreaking | glassBreaking |  | 1.0 s | glassBreaking 1.0 | glass_breaking 1.00, glass_clink 0.98, coin_dropping 0.41 |
| esc50_knocking__1-101336-A-30.wav | knocking | knocking | knocking | 1.8 s | knocking 1.0 | knock 1.00, door 0.99, hammer 0.62 |
| esc50_knocking__1-103995-A-30.wav | knocking | knocking | knocking | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, mosquito_buzz 0.47 |
| esc50_knocking__1-103999-A-30.wav | knocking | knocking |  | 1.0 s | knocking 1.0 | knock 1.00, door 1.00, mosquito_buzz 0.40 |
| esc50_knocking__1-26188-A-30.wav | knocking | knocking | knocking | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, music 0.67 |
| esc50_knocking__1-52290-A-30.wav | knocking | knocking | knocking | 1.8 s | knocking 1.0 | knock 1.00, door 0.98, fly_buzz 0.30 |
| esc50_knocking__1-81001-A-30.wav | knocking | knocking | knocking | 1.8 s | knocking 1.0 | knock 1.00, door 0.98, hammer 0.87 |
| esc50_knocking__1-81001-B-30.wav | knocking | knocking |  | 3.2 s | knocking 1.0 | knock 1.00, door 0.97, hammer 0.83 |
| esc50_knocking__1-82817-A-30.wav | knocking | knocking |  | 1.0 s | knocking 1.0 | knock 1.00, door 1.00, hammer 0.17 |
| esc50_knocking__2-114254-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, music 0.67 |
| esc50_knocking__2-118624-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 0.95, music 0.73 |
| esc50_knocking__2-118625-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 0.99, insect 0.45 |
| esc50_knocking__2-120218-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 0.95, mosquito_buzz 0.32 |
| esc50_knocking__2-120218-B-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, hammer 0.83 |
| esc50_knocking__2-133889-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, music 0.41 |
| esc50_knocking__2-134915-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, music 0.53 |
| esc50_knocking__2-140841-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, hammer 0.38 |
| esc50_knocking__3-144510-A-30.wav | knocking | knocking | knocking | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, music 0.31 |
| esc50_knocking__3-151089-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, music 0.32 |
| esc50_knocking__3-152594-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, music 0.45 |
| esc50_knocking__3-154378-A-30.wav | knocking | knocking |  | 1.0 s | knocking 1.0 | knock 1.00, door 1.00, insect 0.52 |
| esc50_dogBarking__1-100032-A-0.wav | dogBarking | dogBarking |  | 3.2 s | dogBarking 0.85 | dog_bark 0.85, dog 0.82, coyote_howl 0.62 |
| esc50_dogBarking__1-110389-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.92 | dog 0.94, dog_bark 0.92, dog_bow_wow 0.70 |
| esc50_dogBarking__1-30226-A-0.wav | dogBarking | dogBarking |  | 3.2 s | dogBarking 0.93 | dog 0.96, dog_bark 0.93, dog_bow_wow 0.89 |
| esc50_dogBarking__1-30344-A-0.wav | dogBarking | dogBarking | dogBarking | 1.8 s | dogBarking 0.94 | dog 0.96, dog_bark 0.94, dog_bow_wow 0.81 |
| esc50_dogBarking__1-32318-A-0.wav | dogBarking | dogBarking | dogBarking, carHorn | 1.8 s | dogBarking 0.96, carHorn 0.43 | dog 0.98, dog_bark 0.96, dog_bow_wow 0.85 |
| esc50_dogBarking__1-59513-A-0.wav | dogBarking | dogBarking | dogBarking | 1.0 s | dogBarking 0.99 | dog 1.00, dog_bark 0.99, dog_growl 0.96 |
| esc50_dogBarking__1-85362-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.94 | dog 0.98, dog_bark 0.94, dog_bow_wow 0.89 |
| esc50_dogBarking__1-97392-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.97 | dog 0.98, dog_bark 0.97, dog_bow_wow 0.91 |
| esc50_dogBarking__2-114280-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.97 | dog 0.98, dog_bark 0.97, dog_bow_wow 0.84 |
| esc50_dogBarking__2-114587-A-0.wav | dogBarking | dogBarking |  | 1.8 s | dogBarking 0.97 | dog 0.98, dog_bark 0.97, dog_growl 0.90 |
| esc50_dogBarking__2-116400-A-0.wav | dogBarking | dogBarking | dogBarking | 1.8 s | dogBarking 0.97 | dog_bark 0.97, dog 0.97, dog_bow_wow 0.89 |
| esc50_dogBarking__2-117271-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.99 | dog 0.99, dog_bark 0.99, dog_bow_wow 0.96 |
| esc50_dogBarking__2-118072-A-0.wav | dogBarking | dogBarking |  | 1.8 s | dogBarking 0.96 | dog 0.99, dog_bark 0.96, dog_bow_wow 0.95 |
| esc50_dogBarking__2-118964-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.99 | dog 0.99, dog_bark 0.99, dog_bow_wow 0.98 |
| esc50_dogBarking__2-122104-A-0.wav | dogBarking | dogBarking |  | 1.8 s | dogBarking 0.98 | dog 0.99, dog_bark 0.98, dog_bow_wow 0.97 |
| esc50_dogBarking__2-122104-B-0.wav | dogBarking | dogBarking | dogBarking | 1.8 s | dogBarking 0.98, carHorn 0.34 | dog 0.99, dog_bark 0.98, dog_bow_wow 0.94 |
| esc50_dogBarking__3-136288-A-0.wav | dogBarking | dogBarking | dogBarking, siren | 1.8 s | dogBarking 0.95, siren 0.69 | dog 0.99, dog_bark 0.95, dog_bow_wow 0.95 |
| esc50_dogBarking__3-144028-A-0.wav | dogBarking | dogBarking | dogBarking | 1.0 s | dogBarking 0.96 | dog 0.97, dog_bark 0.96, dog_bow_wow 0.90 |
| esc50_dogBarking__3-155312-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.99 | dog 1.00, dog_bark 0.99, dog_bow_wow 0.94 |
| esc50_dogBarking__3-157695-A-0.wav | dogBarking | dogBarking | dogBarking | 1.8 s | dogBarking 0.95 | dog 0.98, dog_bark 0.95, dog_bow_wow 0.87 |
| esc50_babyCrying__1-187207-A-20.wav | babyCrying |  | babyCrying |  | babyCrying 0.64, knocking 0.34 | baby_laughter 0.80, crying_sobbing 0.67, baby_crying 0.64 |
| esc50_babyCrying__1-211527-A-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 0.99 | baby_crying 0.99, crying_sobbing 0.99, children_shouting 0.84 |
| esc50_babyCrying__1-211527-B-20.wav | babyCrying | babyCrying | babyCrying | 4.0 s | babyCrying 0.95 | baby_crying 0.95, crying_sobbing 0.95, laughter 0.80 |
| esc50_babyCrying__1-211527-C-20.wav | babyCrying | babyCrying | babyCrying | 2.5 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 1.00, sheep_bleat 0.90 |
| esc50_babyCrying__1-22694-A-20.wav | babyCrying | babyCrying |  | 2.5 s | babyCrying 0.99 | baby_crying 0.99, crying_sobbing 0.99, laughter 0.71 |
| esc50_babyCrying__1-22694-B-20.wav | babyCrying | babyCrying | babyCrying | 5.5 s | babyCrying 0.98 | baby_crying 0.98, crying_sobbing 0.98, baby_laughter 0.75 |
| esc50_babyCrying__1-60997-A-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 1.00, cough 0.90 |
| esc50_babyCrying__1-60997-B-20.wav | babyCrying | babyCrying | babyCrying | 1.8 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 1.00, babble 0.68 |
| esc50_babyCrying__2-107351-A-20.wav | babyCrying | babyCrying | babyCrying | 2.5 s | babyCrying 0.97 | cat_meow 0.99, cat 0.99, cough 0.98 |
| esc50_babyCrying__2-107351-B-20.wav | babyCrying | babyCrying | babyCrying | 1.8 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 1.00, rooster_crow 0.97 |
| esc50_babyCrying__2-151079-A-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 0.97 | baby_crying 0.97, crying_sobbing 0.97, sheep_bleat 0.79 |
| esc50_babyCrying__2-50665-A-20.wav | babyCrying | babyCrying | babyCrying | 1.8 s | babyCrying 0.98 | baby_crying 0.98, crying_sobbing 0.98, chicken 0.50 |
| esc50_babyCrying__2-50666-A-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 0.99 | baby_crying 0.99, crying_sobbing 0.99, burp 0.88 |
| esc50_babyCrying__2-66637-A-20.wav | babyCrying | babyCrying | babyCrying | 2.5 s | babyCrying 0.95 | sheep_bleat 1.00, baby_laughter 0.98, laughter 0.96 |
| esc50_babyCrying__2-66637-B-20.wav | babyCrying |  | babyCrying, dogBarking |  | babyCrying 0.81, dogBarking 0.7 | dog 0.95, baby_laughter 0.89, laughter 0.87 |
| esc50_babyCrying__2-80482-A-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 1.0, carHorn 0.26 | baby_crying 1.00, crying_sobbing 1.00, cough 0.72 |
| esc50_babyCrying__3-151080-A-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 0.99 | baby_crying 0.99, crying_sobbing 0.99, baby_laughter 0.89 |
| esc50_babyCrying__3-151081-A-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 1.0 | crying_sobbing 1.00, baby_crying 1.00, sigh 0.94 |
| esc50_babyCrying__3-151081-B-20.wav | babyCrying | babyCrying | babyCrying | 1.8 s | babyCrying 0.97 | crying_sobbing 0.97, baby_crying 0.97, laughter 0.70 |
| esc50_babyCrying__3-152007-A-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 1.00, humming 0.59 |
| esc50_negative_clock_alarm__1-13613-A-37.wav | negative:clock_alarm | smokeAlarm | smokeAlarm |  | smokeAlarm 0.77, siren 0.24 | telephone_bell_ringing 0.99, telephone 0.99, alarm_clock 0.95 |
| esc50_negative_clock_alarm__1-14262-A-37.wav | negative:clock_alarm |  | bicycleBell |  | bicycleBell 0.41 | alarm_clock 1.00, telephone 0.90, clock 0.88 |
| esc50_negative_clock_alarm__1-34853-A-37.wav | negative:clock_alarm |  | carHorn, smokeAlarm |  | smokeAlarm 0.72, carHorn 0.48 | telephone 0.91, telephone_bell_ringing 0.77, alarm_clock 0.77 |
| esc50_negative_clock_alarm__1-67033-A-37.wav | negative:clock_alarm |  |  |  |  | alarm_clock 0.89, telephone 0.71, telephone_bell_ringing 0.64 |
| esc50_negative_church_bells__1-13571-A-46.wav | negative:church_bells |  |  |  | carHorn 0.2 | church_bell 1.00, bell 0.99, insect 0.89 |
| esc50_negative_church_bells__1-13572-A-46.wav | negative:church_bells |  |  |  |  | church_bell 0.99, bell 0.97, music 0.78 |
| esc50_negative_church_bells__1-21421-A-46.wav | negative:church_bells |  | carHorn |  | carHorn 0.6 | church_bell 1.00, bell 0.99, insect 0.62 |
| esc50_negative_church_bells__1-22804-A-46.wav | negative:church_bells |  |  |  |  | bell 0.98, church_bell 0.98, bird 0.42 |
| esc50_negative_engine__1-18527-A-44.wav | negative:engine |  |  |  |  | engine 0.69, gunshot_gunfire 0.66, artillery_fire 0.59 |
| esc50_negative_engine__1-18527-B-44.wav | negative:engine |  |  |  |  | bus 0.54, mosquito_buzz 0.53, artillery_fire 0.45 |
| esc50_negative_engine__1-22882-A-44.wav | negative:engine |  |  |  | knocking 0.35 | door 0.80, fly_buzz 0.64, mosquito_buzz 0.62 |
| esc50_negative_engine__1-50454-A-44.wav | negative:engine |  |  |  |  | helicopter 0.82, mosquito_buzz 0.77, insect 0.74 |
| esc50_negative_train__1-119125-A-45.wav | negative:train |  |  |  |  | rail_transport 0.85, train 0.79, train_wheels_squealing 0.76 |
| esc50_negative_train__1-54065-A-45.wav | negative:train |  |  |  |  | rail_transport 0.83, train 0.73, railroad_car 0.69 |
| esc50_negative_train__1-54065-B-45.wav | negative:train |  |  |  |  | thunder 0.80, thunderstorm 0.79, door_sliding 0.69 |
| esc50_negative_train__1-62509-A-45.wav | negative:train |  |  |  |  | rail_transport 0.92, train 0.90, railroad_car 0.86 |
| esc50_negative_rain__1-17367-A-10.wav | negative:rain |  |  |  |  | water 0.83, rain 0.64, raindrop 0.53 |
| esc50_negative_rain__1-21189-A-10.wav | negative:rain |  |  |  |  | rain 0.90, water 0.84, insect 0.53 |
| esc50_negative_rain__1-26222-A-10.wav | negative:rain |  |  |  |  | water 0.81, rain 0.79, gunshot_gunfire 0.48 |
| esc50_negative_rain__1-29561-A-10.wav | negative:rain |  |  |  |  | water 0.44, mosquito_buzz 0.40, blender 0.35 |
| esc50_negative_wind__1-137296-A-16.wav | negative:wind |  |  |  |  | thunder 0.83, thunderstorm 0.83, mosquito_buzz 0.72 |
| esc50_negative_wind__1-29532-A-16.wav | negative:wind |  |  |  |  | aircraft 0.86, train_wheels_squealing 0.80, rail_transport 0.75 |
| esc50_negative_wind__1-47709-A-16.wav | negative:wind |  |  |  |  | thunderstorm 0.86, thunder 0.85, eruption 0.71 |
| esc50_negative_wind__1-47714-A-16.wav | negative:wind |  |  |  |  | eruption 0.91, boom 0.76, whoosh_swoosh_swish 0.54 |
| esc50_negative_footsteps__1-155858-A-25.wav | negative:footsteps |  |  |  |  | person_walking 0.63, playing_tennis 0.56, gunshot_gunfire 0.52 |
| esc50_negative_footsteps__1-155858-B-25.wav | negative:footsteps |  |  |  | knocking 0.24 | person_walking 0.77, playing_tennis 0.36, firecracker 0.30 |
| esc50_negative_footsteps__1-155858-C-25.wav | negative:footsteps |  |  |  |  | person_walking 0.62, playing_tennis 0.43, insect 0.38 |
| esc50_negative_footsteps__1-155858-D-25.wav | negative:footsteps |  |  |  |  | person_walking 0.42, fireworks 0.33, mosquito_buzz 0.22 |
| esc50_negative_vacuum_cleaner__1-100210-A-36.wav | negative:vacuum_cleaner |  |  |  |  | vacuum_cleaner 1.00, mosquito_buzz 0.56, insect 0.44 |
| esc50_negative_vacuum_cleaner__1-100210-B-36.wav | negative:vacuum_cleaner |  |  |  | smokeAlarm 0.23 | vacuum_cleaner 0.88, bell 0.41, tuning_fork 0.35 |
| esc50_negative_vacuum_cleaner__1-19840-A-36.wav | negative:vacuum_cleaner |  |  |  |  | vacuum_cleaner 0.47, fly_buzz 0.46, mosquito_buzz 0.40 |
| esc50_negative_vacuum_cleaner__1-19872-A-36.wav | negative:vacuum_cleaner |  |  |  |  | vacuum_cleaner 0.87, mosquito_buzz 0.39, blender 0.35 |
| esc50_negative_laughing__1-1791-A-26.wav | negative:laughing |  |  |  |  | laughter 0.94, mosquito_buzz 0.90, chuckle_chortle 0.76 |
| esc50_negative_laughing__1-30039-A-26.wav | negative:laughing |  |  |  |  | laughter 0.87, chuckle_chortle 0.75, speech 0.58 |
| esc50_negative_laughing__1-30043-A-26.wav | negative:laughing |  |  |  |  | laughter 0.97, chuckle_chortle 0.91, snicker 0.65 |
| esc50_negative_laughing__1-33658-A-26.wav | negative:laughing |  |  |  |  | sneeze 1.00, laughter 0.97, giggling 0.79 |
| esc50_negative_keyboard_typing__1-137-A-32.wav | negative:keyboard_typing |  | knocking |  | knocking 0.38 | typing 0.98, insect 0.97, typing_computer_keyboard 0.95 |
| esc50_negative_keyboard_typing__1-53501-A-32.wav | negative:keyboard_typing |  |  |  |  | typing_computer_keyboard 0.98, typing 0.97, wood_cracking 0.72 |
| esc50_negative_keyboard_typing__1-61212-A-32.wav | negative:keyboard_typing |  |  |  |  | typing 0.97, typing_computer_keyboard 0.83, typewriter 0.77 |
| esc50_negative_keyboard_typing__1-62594-A-32.wav | negative:keyboard_typing |  |  |  |  | typing 0.85, typing_computer_keyboard 0.69, typewriter 0.59 |
| esc50_negative_helicopter__1-172649-A-40.wav | negative:helicopter |  |  |  |  | aircraft 0.78, insect 0.62, mosquito_buzz 0.52 |
| esc50_negative_helicopter__1-172649-B-40.wav | negative:helicopter |  |  |  |  | helicopter 0.88, aircraft 0.84, airplane 0.60 |
| esc50_negative_helicopter__1-172649-C-40.wav | negative:helicopter |  |  |  |  | helicopter 0.95, aircraft 0.90, insect 0.43 |
| esc50_negative_helicopter__1-172649-D-40.wav | negative:helicopter |  |  |  |  | gunshot_gunfire 0.98, helicopter 0.96, aircraft 0.87 |
| esc50_negative_airplane__1-11687-A-47.wav | negative:airplane |  |  |  |  | airplane 0.94, aircraft 0.84, vacuum_cleaner 0.66 |
| esc50_negative_airplane__1-24796-A-47.wav | negative:airplane |  |  |  |  | aircraft 0.98, airplane 0.98, insect 0.55 |
| esc50_negative_airplane__1-36929-A-47.wav | negative:airplane |  |  |  |  | foghorn 0.81, music 0.71, keyboard_musical 0.60 |
| esc50_negative_airplane__1-43807-A-47.wav | negative:airplane |  |  |  |  | foghorn 0.82, aircraft 0.80, airplane 0.52 |
| esc50_negative_washing_machine__1-21896-A-35.wav | negative:washing_machine |  |  |  | reversing 0.29 | telephone 0.77, alarm_clock 0.74, telephone_bell_ringing 0.61 |
| esc50_negative_washing_machine__1-23996-A-35.wav | negative:washing_machine |  |  |  |  | mosquito_buzz 0.74, rail_transport 0.71, blender 0.70 |
| esc50_negative_washing_machine__1-23996-B-35.wav | negative:washing_machine |  |  |  |  | aircraft 0.93, airplane 0.93, engine 0.61 |
| esc50_negative_washing_machine__1-27165-A-35.wav | negative:washing_machine |  |  |  |  | blender 0.78, water 0.60, music 0.56 |
| esc50_negative_coughing__1-19111-A-24.wav | negative:coughing |  |  |  |  | cough 0.99, burp 0.34, music 0.18 |
| esc50_negative_coughing__1-19118-A-24.wav | negative:coughing |  |  |  |  | hiccup 0.44, burp 0.38, cough 0.22 |
| esc50_negative_coughing__1-30830-A-24.wav | negative:coughing |  |  |  |  | cough 1.00, music 0.30, burp 0.29 |
| esc50_negative_coughing__1-52266-A-24.wav | negative:coughing |  |  |  |  | cough 1.00, hiccup 0.95, burp 0.85 |
| esc50_negative_clapping__1-104089-A-22.wav | negative:clapping |  |  |  |  | clapping 0.99, applause 0.87, mosquito_buzz 0.61 |
| esc50_negative_clapping__1-104089-B-22.wav | negative:clapping |  |  |  |  | clapping 0.94, applause 0.88, crowd 0.60 |
| esc50_negative_clapping__1-105224-A-22.wav | negative:clapping |  |  |  |  | clapping 0.94, applause 0.90, insect 0.70 |
| esc50_negative_clapping__1-110537-A-22.wav | negative:clapping |  |  |  |  | clapping 0.76, applause 0.69, gunshot_gunfire 0.50 |
| esc50_negative_door_wood_creaks__1-51805-A-33.wav | negative:door_wood_creaks |  | babyCrying |  | babyCrying 0.99, knocking 0.3, carHorn 0.29 | elk_bugle 1.00, horse_neigh 1.00, baby_crying 0.99 |
| esc50_negative_door_wood_creaks__1-51805-B-33.wav | negative:door_wood_creaks |  | carHorn |  | carHorn 0.9 | elk_bugle 0.99, squeak 0.98, air_horn 0.90 |
| esc50_negative_door_wood_creaks__1-51805-C-33.wav | negative:door_wood_creaks |  | carHorn |  | carHorn 0.95 | bird_squawk 0.99, elk_bugle 0.98, air_horn 0.95 |
| esc50_negative_door_wood_creaks__1-51805-D-33.wav | negative:door_wood_creaks |  |  |  | carHorn 0.24 | elk_bugle 1.00, squeak 0.73, cat_meow 0.72 |
| esc50_negative_can_opening__1-101404-A-34.wav | negative:can_opening |  |  |  |  | finger_snapping 1.00, click 0.60, mosquito_buzz 0.33 |
| esc50_negative_can_opening__1-41615-A-34.wav | negative:can_opening |  |  |  |  | finger_snapping 1.00, click 0.56, glass_clink 0.50 |
| esc50_negative_can_opening__1-43764-A-34.wav | negative:can_opening |  |  |  |  | camera 0.77, wood_cracking 0.66, finger_snapping 0.57 |
| esc50_negative_can_opening__1-58846-A-34.wav | negative:can_opening |  |  |  |  | slurp 0.75, wood_cracking 0.55, slap_smack 0.53 |
| esc50_negative_rooster__1-26806-A-1.wav | negative:rooster |  |  |  |  | rooster_crow 1.00, chicken 1.00, fowl 1.00 |
| esc50_negative_rooster__1-27724-A-1.wav | negative:rooster |  |  |  |  | rooster_crow 1.00, chicken 0.99, fowl 0.99 |
| esc50_negative_rooster__1-34119-A-1.wav | negative:rooster |  |  |  |  | rooster_crow 1.00, chicken 0.99, fowl 0.98 |
| esc50_negative_rooster__1-34119-B-1.wav | negative:rooster |  |  |  |  | rooster_crow 1.00, chicken 1.00, fowl 1.00 |
| esc50_negative_cat__1-34094-A-5.wav | negative:cat |  | siren |  | siren 0.77, babyCrying 0.29, carHorn 0.26 | cat_meow 1.00, cat 1.00, emergency_vehicle 0.77 |
| esc50_negative_cat__1-34094-B-5.wav | negative:cat |  | babyCrying |  | babyCrying 0.75 | cat_meow 1.00, cat 1.00, baby_crying 0.75 |
| esc50_negative_cat__1-47819-A-5.wav | negative:cat |  |  |  |  | cat_meow 0.99, cat 0.99, water 0.33 |
| esc50_negative_cat__1-47819-B-5.wav | negative:cat |  |  |  |  | cat_meow 1.00, cat 0.99, mosquito_buzz 0.65 |
| esc50_negative_chainsaw__1-116765-A-41.wav | negative:chainsaw |  |  |  |  | engine 0.94, chainsaw 0.93, engine_accelerating_revving 0.88 |
| esc50_negative_chainsaw__1-19898-A-41.wav | negative:chainsaw |  | glassBreaking |  | glassBreaking 0.39 | chainsaw 0.94, engine 0.92, hedge_trimmer 0.74 |
| esc50_negative_chainsaw__1-19898-B-41.wav | negative:chainsaw |  |  |  |  | chainsaw 0.99, engine 0.98, hedge_trimmer 0.58 |
| esc50_negative_chainsaw__1-19898-C-41.wav | negative:chainsaw |  |  |  |  | chainsaw 1.00, engine 0.98, hedge_trimmer 0.83 |
| esc50_negative_fireworks__1-115545-A-48.wav | negative:fireworks |  |  |  |  | thunder 0.99, thunderstorm 0.99, rain 0.64 |
| esc50_negative_fireworks__1-115545-B-48.wav | negative:fireworks |  |  |  |  | firecracker 0.75, gunshot_gunfire 0.59, fireworks 0.58 |
| esc50_negative_fireworks__1-115545-C-48.wav | negative:fireworks |  |  |  |  | artillery_fire 0.92, gunshot_gunfire 0.89, firecracker 0.83 |
| esc50_negative_fireworks__1-115546-A-48.wav | negative:fireworks |  |  |  |  | thunder 0.97, thunderstorm 0.97, fireworks 0.91 |
| esc50_negative_water_drops__1-12653-A-15.wav | negative:water_drops |  |  |  |  | liquid_dripping 0.90, liquid_filling_container 0.65, liquid_squishing 0.65 |
| esc50_negative_water_drops__1-12654-A-15.wav | negative:water_drops |  |  |  |  | liquid_dripping 0.54, mosquito_buzz 0.45, click 0.40 |
| esc50_negative_water_drops__1-12654-B-15.wav | negative:water_drops |  |  |  |  | mosquito_buzz 0.37, tick 0.22, chopping_food 0.21 |
| esc50_negative_water_drops__1-16746-A-15.wav | negative:water_drops |  |  |  |  | liquid_dripping 0.51, tick 0.46, whoosh_swoosh_swish 0.44 |
| esc50_negative_toilet_flush__1-20736-A-18.wav | negative:toilet_flush |  |  |  |  | toilet_flush 1.00, water 0.77, stream_burbling 0.63 |
| esc50_negative_toilet_flush__1-28005-A-18.wav | negative:toilet_flush |  |  |  |  | toilet_flush 1.00, water 0.54, liquid_filling_container 0.33 |
| esc50_negative_toilet_flush__1-30214-A-18.wav | negative:toilet_flush |  |  |  |  | toilet_flush 1.00, drawer_open_close 0.34, whoosh_swoosh_swish 0.32 |
| esc50_negative_toilet_flush__1-46274-A-18.wav | negative:toilet_flush |  |  |  |  | toilet_flush 1.00, music 0.71, percussion 0.58 |
| esc50_negative_clock_tick__1-21934-A-38.wav | negative:clock_tick |  |  |  |  | clock 0.78, insect 0.50, music 0.44 |
| esc50_negative_clock_tick__1-21935-A-38.wav | negative:clock_tick |  |  |  |  | insect 0.79, fly_buzz 0.77, mosquito_buzz 0.74 |
| esc50_negative_clock_tick__1-35687-A-38.wav | negative:clock_tick |  |  |  | knocking 0.28 | hammer 0.72, tick 0.70, tick_tock 0.67 |
| esc50_negative_clock_tick__1-42139-A-38.wav | negative:clock_tick |  |  |  |  | pig_oink 0.62, mosquito_buzz 0.51, insect 0.36 |
| fs_doorbell__81072.wav | doorbell | doorbell |  | 1.8 s | doorbell 1.0 | door_bell 1.00, door 0.99, church_bell 0.86 |
| fs_doorbell__177875.wav | doorbell |  | bicycleBell |  | bicycleBell 0.38, carHorn 0.25 | telephone 0.82, telephone_bell_ringing 0.66, rail_transport 0.45 |
| fs_doorbell__275629.wav | doorbell | bicycleBell | bicycleBell |  | bicycleBell 0.9 | telephone_bell_ringing 1.00, telephone 0.98, bicycle_bell 0.90 |
| fs_doorbell__106270.wav | doorbell |  | bicycleBell, carHorn |  | bicycleBell 0.97, carHorn 0.51, smokeAlarm 0.3, reversing 0.24 | telephone_bell_ringing 1.00, telephone 1.00, bicycle_bell 0.97 |
| fs_doorbell__168029.wav | doorbell | doorbell | doorbell | 3.2 s | doorbell 1.0 | door_bell 1.00, door 0.99, music 0.88 |
| fs_doorbell__440870.wav | doorbell | bicycleBell | bicycleBell |  | bicycleBell 0.99, carHorn 0.29 | telephone_bell_ringing 1.00, telephone 0.99, bicycle_bell 0.99 |
| fs_doorbell__410384.wav | doorbell | doorbell |  | 1.8 s | doorbell 1.0 | door_bell 1.00, door 1.00, bell 0.62 |
| fs_doorbell__330400.wav | doorbell |  |  |  |  | drill 0.79, power_tool 0.75, blender 0.75 |
| fs_doorbell__455760.wav | doorbell | doorbell | doorbell, carHorn | 1.8 s | doorbell 1.0, carHorn 0.4, siren 0.22 | door_bell 1.00, door 1.00, tuning_fork 0.74 |
| fs_smokeAlarm__557484.wav | smokeAlarm | smokeAlarm | smokeAlarm | 2.5 s | smokeAlarm 1.0, siren 0.3 | smoke_detector 1.00, synthesizer 0.78, cricket_chirp 0.76 |
| fs_smokeAlarm__666761.wav | smokeAlarm | smokeAlarm |  | 2.5 s | smokeAlarm 1.0 | smoke_detector 1.00, wind_chime 0.93, chime 0.90 |
| fs_smokeAlarm__369848.wav | smokeAlarm | smokeAlarm |  | 1.8 s | smokeAlarm 1.0 | smoke_detector 1.00, beep 0.60, music 0.16 |
| fs_smokeAlarm__155006.wav | smokeAlarm | smokeAlarm | reversing | 1.8 s | smokeAlarm 1.0, reversing 0.42 | smoke_detector 1.00, beep 0.78, truck 0.44 |
| fs_smokeAlarm__345497.wav | smokeAlarm | smokeAlarm |  | 1.8 s | smokeAlarm 1.0 | smoke_detector 1.00, beep 0.63, mosquito_buzz 0.19 |
| fs_smokeAlarm__530094.wav | smokeAlarm | smokeAlarm |  | 3.2 s | smokeAlarm 0.99 | smoke_detector 0.99, beep 0.62, music 0.19 |
| fs_reversing__449081.wav | reversing | reversing |  | 4.0 s | reversing 0.96, smokeAlarm 0.21 | truck 0.98, reverse_beeps 0.96, beep 0.60 |
| fs_reversing__459993.wav | reversing | reversing | reversing, smokeAlarm, knocking | 3.2 s | reversing 1.0, knocking 0.95, smokeAlarm 0.45, carHorn 0.24 | reverse_beeps 1.00, truck 1.00, door 0.98 |
| fs_reversing__162731.wav | reversing | reversing | reversing, siren, carHorn | 4.8 s | reversing 1.0, siren 0.65, carHorn 0.37 | reverse_beeps 1.00, truck 1.00, emergency_vehicle 0.65 |
| fs_reversing__177190.wav | reversing | reversing | reversing | 2.5 s | reversing 1.0 | reverse_beeps 1.00, truck 1.00, door 0.74 |
| fs_reversing__772804.wav | reversing |  |  |  |  | engine 0.54, microwave_oven 0.51, music 0.36 |
| fs_reversing__155421.wav | reversing | reversing | reversing | 22.8 s | reversing 0.97, smokeAlarm 0.25 | reverse_beeps 0.97, truck 0.93, rail_transport 0.68 |
| fs_bicycleBell__131990.wav | bicycleBell | bicycleBell | bicycleBell, carHorn | 17.5 s | bicycleBell 1.0, carHorn 0.38, reversing 0.23 | bicycle_bell 1.00, bell 0.99, zipper 0.85 |
| fs_bicycleBell__173000.wav | bicycleBell |  | bicycleBell |  | bicycleBell 0.62 | tuning_fork 0.96, bell 0.91, bicycle_bell 0.62 |
| fs_bicycleBell__173001.wav | bicycleBell | bicycleBell | carHorn, bicycleBell | 1.0 s | bicycleBell 1.0, carHorn 0.39 | bicycle_bell 1.00, bell 1.00, telephone 0.47 |
| fs_bicycleBell__186096.wav | bicycleBell | bicycleBell | bicycleBell, smokeAlarm | 1.8 s | bicycleBell 0.98, smokeAlarm 0.39 | bell 0.99, bicycle_bell 0.98, tuning_fork 0.73 |
| fs_bicycleBell__131989.wav | bicycleBell | bicycleBell | smokeAlarm, bicycleBell, carHorn | 2.5 s | bicycleBell 0.86, carHorn 0.55, smokeAlarm 0.43, doorbell 0.26, reversing 0.23 | bell 1.00, tuning_fork 0.99, chime 0.99 |
| fs_bicycleBell__152953.wav | bicycleBell |  | bicycleBell |  | bicycleBell 0.73 | bell 0.95, tuning_fork 0.88, bicycle_bell 0.73 |
| fs_bicycleBell__431320.wav | bicycleBell |  | smokeAlarm |  | smokeAlarm 0.55 | tuning_fork 0.93, bell 0.68, smoke_detector 0.55 |
| fs_bicycleBell__383339.wav | bicycleBell | bicycleBell | bicycleBell | 1.8 s | bicycleBell 1.0 | bicycle_bell 1.00, bell 1.00, telephone 0.92 |
| fs_bicycleBell__643932.wav | bicycleBell | bicycleBell | bicycleBell | 1.8 s | bicycleBell 1.0 | bicycle_bell 1.00, bell 0.99, telephone 0.68 |
| fs_bicycleBell__387884.wav | bicycleBell |  | bicycleBell, doorbell |  | bicycleBell 0.77, doorbell 0.52 | bell 0.99, tuning_fork 0.99, insect 0.94 |
| fs_bicycleBell__536554.wav | bicycleBell | bicycleBell |  | 1.8 s | bicycleBell 0.85, carHorn 0.21 | bell 0.99, tuning_fork 0.99, bicycle_bell 0.85 |
| librosa_negative_speech__198-209-0000.wav | negative:speech |  |  |  |  | speech 0.99, shout 0.37, music 0.36 |
| librosa_negative_speech__3436-172162-0000.wav | negative:speech |  |  |  |  | speech 1.00, mosquito_buzz 0.70, click 0.70 |
| librosa_negative_speech__5703-47212-0000.wav | negative:speech |  |  |  |  | speech 0.99, insect 0.52, mosquito_buzz 0.50 |
| librosa_negative_music__147793__setuniman__sweet-waltz-0i-22mi.wav | negative:music |  |  |  |  | music 0.93, keyboard_musical 0.85, ringtone 0.84 |
| librosa_negative_music__442789__lena-orsa__happy-music-pistachio.wav | negative:music |  |  |  |  | music 0.92, piano 0.91, keyboard_musical 0.91 |
| librosa_negative_music__Hungarian_Dance_number_5_-_Allegro_in_F_.wav | negative:music |  |  |  |  | music 0.96, applause 0.95, orchestra 0.95 |
| librosa_negative_music__Karissa_Hobbs_-_Lets_Go_Fishin.wav | negative:music |  |  |  |  | music 0.96, plucked_string_instrument 0.93, humming 0.84 |
| librosa_negative_music__Kevin_MacLeod_-_P_I_Tchaikovsky_Dance_of.wav | negative:music |  |  |  |  | music 0.96, saxophone 0.94, foghorn 0.94 |
| librosa_negative_music__Kevin_MacLeod_-_Vibe_Ace.wav | negative:music |  |  |  |  | music 0.96, double_bass 0.94, keyboard_musical 0.92 |
| librosa_negative_music__admiralbob77_-_Choice_-_Drum-bass.wav | negative:music |  |  |  |  | music 0.98, percussion 0.96, bass_guitar 0.95 |
| librosa_negative_music__sorohanro_-_solo-trumpet-06.wav | negative:music |  | carHorn |  | carHorn 0.37 | trumpet 0.99, brass_instrument 0.97, music 0.94 |
| siren__American_police_siren_i.wav | siren | siren | siren | 4.0 s | siren 0.98, carHorn 0.25 | emergency_vehicle 0.98, ambulance_siren 0.90, police_siren 0.89 |
| siren__Siren.wav | siren |  |  |  |  | insect 0.81, whistling 0.70, mosquito_buzz 0.58 |
| siren__Ambulance_Sounds2.wav | siren | siren | siren | 2.5 s | siren 0.96 | emergency_vehicle 0.96, police_siren 0.90, ambulance_siren 0.70 |
| siren__Het_voorbijrijden_van_een_ambulance_met_sirene_SoundCloud_Be.wav | siren | carHorn, siren | carHorn, siren | 3.2 s | siren 0.9, carHorn 0.9 | emergency_vehicle 0.90, air_horn 0.90, truck 0.87 |
| siren__Het_aankomen_en_stoppen_van_een_ambulance_met_sirene_SoundCl.wav | siren | carHorn, siren | carHorn | 3.2 s | carHorn 0.98, siren 0.86 | air_horn 0.98, car_horn 0.96, truck 0.95 |
| siren__Whelen.wav | siren | siren |  | 2.5 s | siren 0.98 | coyote_howl 0.98, emergency_vehicle 0.98, police_siren 0.97 |
| doorbell__Doorbell_cheap_dingdong.wav | doorbell | doorbell | doorbell | 1.8 s | doorbell 1.0 | door_bell 1.00, door 0.99, glass_clink 0.81 |
| doorbell__Doorbell_classic_dingdong.wav | doorbell |  | doorbell |  | doorbell 1.0 | door_bell 1.00, door 0.99, bell 0.98 |
| doorbell__Doorbell.wav | doorbell | doorbell |  | 1.0 s | doorbell 0.99 | door_bell 0.99, door 0.96, mosquito_buzz 0.73 |
| doorbell__Mechanical_doorbel.wav | doorbell | doorbell | doorbell | 3.2 s | doorbell 1.0 | door_bell 1.00, door 1.00, bell 0.79 |
| doorbell__Ladenklingel.wav | doorbell | bicycleBell |  |  | bicycleBell 1.0, carHorn 0.3 | bicycle_bell 1.00, bell 1.00, music 0.55 |