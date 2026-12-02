Speaker playback simulation (not real media on its own): 10 clips per kind (smoke alarm 6) and 11 negatives from the real set, band-limited to 300 Hz–7 kHz (a laptop or phone speaker), at 35 % volume, with pink room noise (ffmpeg `highpass=f=300,lowpass=f=7000,volume=0.35` + `anoisesrc=color=pink:amplitude=0.02`).

| kind | n | alerted (hit) | weak hint only | missed | wrong-kind alerts | median time to alert |
|---|---|---|---|---|---|---|
| siren | 10 | 9 | 1 | 0 | 1 | 1.8 s |
| carHorn | 10 | 7 | 1 | 2 | 0 | 1.8 s |
| smokeAlarm | 6 | 6 | 0 | 0 | 0 | 2.5 s |
| knocking | 10 | 6 | 4 | 0 | 0 | 1.8 s |
| doorbell | 10 | 4 | 1 | 5 | 1 | 1.8 s |
| dogBarking | 10 | 9 | 1 | 0 | 0 | 1.0 s |
| babyCrying | 10 | 10 | 0 | 0 | 0 | 2.5 s |
| negatives (speech, music, street…) | 11 | — | 2 files with a hint | — | 0 alerts in 0 files (7.4 min) | — |

Per file:

| file | expected | alerts | hints | first alert | peaks (kinds ≥ 0.2) | classifier top 3 |
|---|---|---|---|---|---|---|
| esc50_siren__1-31482-A-42.wav | siren | siren |  | 5.5 s | siren 0.91 | emergency_vehicle 0.91, police_siren 0.59, music 0.50 |
| esc50_siren__1-31482-B-42.wav | siren | siren |  | 1.8 s | siren 0.97 | emergency_vehicle 0.97, police_siren 0.93, siren 0.71 |
| esc50_siren__1-54084-A-42.wav | siren | siren | siren | 2.5 s | siren 1.0, carHorn 0.25 | civil_defense_siren 1.00, siren 0.92, insect 0.77 |
| esc50_siren__1-76831-A-42.wav | siren | siren |  | 1.8 s | siren 0.99 | emergency_vehicle 0.99, police_siren 0.96, ambulance_siren 0.82 |
| esc50_siren__1-76831-B-42.wav | siren | siren |  | 2.5 s | siren 0.99 | emergency_vehicle 0.99, ambulance_siren 0.97, police_siren 0.95 |
| esc50_siren__1-76831-C-42.wav | siren | siren |  | 1.8 s | siren 0.98, carHorn 0.26 | emergency_vehicle 0.98, police_siren 0.93, ambulance_siren 0.91 |
| esc50_siren__1-76831-D-42.wav | siren | siren | carHorn | 2.5 s | siren 0.98, carHorn 0.86 | emergency_vehicle 0.98, police_siren 0.92, car_horn 0.86 |
| esc50_siren__1-76831-E-42.wav | siren | siren | siren | 1.8 s | siren 0.99, carHorn 0.27 | emergency_vehicle 0.99, police_siren 0.96, ambulance_siren 0.87 |
| esc50_siren__2-43802-A-42.wav | siren | carHorn | siren |  | carHorn 0.81, siren 0.8 | car_horn 0.81, fire_engine_siren 0.80, emergency_vehicle 0.79 |
| esc50_siren__2-43806-A-42.wav | siren | siren |  | 1.8 s | siren 0.97 | emergency_vehicle 0.97, police_siren 0.94, siren 0.62 |
| esc50_carHorn__1-17124-A-43.wav | carHorn |  | carHorn |  | carHorn 0.65 | car_horn 0.65, air_horn 0.30, music 0.25 |
| esc50_carHorn__1-19026-A-43.wav | carHorn | carHorn |  | 1.0 s | carHorn 0.99 | car_horn 0.99, air_horn 0.81, truck 0.74 |
| esc50_carHorn__1-24074-A-43.wav | carHorn | carHorn |  | 1.8 s | carHorn 0.92, siren 0.28 | car_horn 0.92, mosquito_buzz 0.48, air_horn 0.39 |
| esc50_carHorn__1-24076-A-43.wav | carHorn | carHorn | siren, carHorn | 1.8 s | carHorn 0.99, siren 0.46 | car_horn 0.99, air_horn 0.97, truck 0.94 |
| esc50_carHorn__1-254507-A-43.wav | carHorn |  |  |  |  | insect 0.92, mosquito_buzz 0.87, cat_meow 0.83 |
| esc50_carHorn__1-26176-A-43.wav | carHorn | carHorn |  | 1.0 s | carHorn 0.91 | car_horn 0.91, telephone 0.62, telephone_bell_ringing 0.41 |
| esc50_carHorn__1-26177-A-43.wav | carHorn |  |  |  | carHorn 0.24 | train_horn 0.76, rail_transport 0.71, train 0.70 |
| esc50_carHorn__1-28808-A-43.wav | carHorn | carHorn | siren, carHorn | 1.0 s | carHorn 0.97, siren 0.65 | car_horn 0.97, air_horn 0.85, insect 0.82 |
| esc50_carHorn__2-100648-A-43.wav | carHorn | carHorn | carHorn | 1.8 s | carHorn 1.0, smokeAlarm 0.24 | car_horn 1.00, truck 0.75, traffic_noise 0.58 |
| esc50_carHorn__2-125520-A-43.wav | carHorn | carHorn | carHorn | 2.5 s | carHorn 0.98 | car_horn 0.98, air_horn 0.76, truck 0.72 |
| esc50_knocking__1-101336-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, fireworks 0.32 |
| esc50_knocking__1-103995-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 0.99, chicken 0.25 |
| esc50_knocking__1-103999-A-30.wav | knocking | knocking |  | 1.8 s | knocking 1.0 | knock 1.00, door 0.99, waterfall 0.30 |
| esc50_knocking__1-26188-A-30.wav | knocking | knocking | knocking | 1.8 s | knocking 1.0 | knock 1.00, door 1.00, hammer 0.57 |
| esc50_knocking__1-52290-A-30.wav | knocking | knocking |  | 1.8 s | knocking 0.96 | knock 0.96, door 0.85, door_slam 0.31 |
| esc50_knocking__1-81001-A-30.wav | knocking | knocking | knocking | 3.2 s | knocking 1.0 | knock 1.00, door 1.00, hammer 0.80 |
| esc50_knocking__1-81001-B-30.wav | knocking |  | knocking |  | knocking 0.99 | knock 0.99, door 0.82, hammer 0.75 |
| esc50_knocking__1-82817-A-30.wav | knocking |  | knocking |  | knocking 1.0 | knock 1.00, door 0.99, hammer 0.31 |
| esc50_knocking__2-114254-A-30.wav | knocking |  | knocking |  | knocking 0.93 | knock 0.93, door 0.57, chopping_food 0.38 |
| esc50_knocking__2-118624-A-30.wav | knocking |  | knocking |  | knocking 1.0 | knock 1.00, door 0.97, fireworks 0.35 |
| esc50_dogBarking__1-100032-A-0.wav | dogBarking |  | dogBarking |  | dogBarking 0.63 | coyote_howl 0.82, dog_bark 0.63, dog 0.46 |
| esc50_dogBarking__1-110389-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.77 | dog 0.84, dog_bark 0.77, dog_bow_wow 0.61 |
| esc50_dogBarking__1-30226-A-0.wav | dogBarking | dogBarking | dogBarking, carHorn | 4.0 s | dogBarking 0.84, carHorn 0.43 | dog 0.85, dog_bark 0.84, dog_bow_wow 0.68 |
| esc50_dogBarking__1-30344-A-0.wav | dogBarking | dogBarking | dogBarking | 1.8 s | dogBarking 0.9 | dog 0.94, dog_bark 0.90, dog_bow_wow 0.81 |
| esc50_dogBarking__1-32318-A-0.wav | dogBarking | dogBarking | dogBarking | 1.8 s | dogBarking 0.9 | dog 0.93, dog_bark 0.90, dog_bow_wow 0.68 |
| esc50_dogBarking__1-59513-A-0.wav | dogBarking | dogBarking | dogBarking | 1.0 s | dogBarking 0.93 | dog 0.95, dog_bark 0.93, dog_bow_wow 0.84 |
| esc50_dogBarking__1-85362-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.89 | dog 0.94, dog_bark 0.89, dog_bow_wow 0.87 |
| esc50_dogBarking__1-97392-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.95 | dog 0.96, dog_bark 0.95, dog_bow_wow 0.90 |
| esc50_dogBarking__2-114280-A-0.wav | dogBarking | dogBarking |  | 1.0 s | dogBarking 0.95 | dog 0.98, dog_bark 0.95, dog_bow_wow 0.87 |
| esc50_dogBarking__2-114587-A-0.wav | dogBarking | dogBarking |  | 1.8 s | dogBarking 0.95 | dog 0.98, dog_bark 0.95, dog_bow_wow 0.88 |
| esc50_babyCrying__1-187207-A-20.wav | babyCrying | babyCrying | babyCrying | 4.0 s | babyCrying 0.84 | cat_meow 0.88, cat 0.84, baby_crying 0.84 |
| esc50_babyCrying__1-211527-A-20.wav | babyCrying | babyCrying | babyCrying | 4.8 s | babyCrying 0.97 | cat_meow 1.00, cat 1.00, baby_crying 0.97 |
| esc50_babyCrying__1-211527-B-20.wav | babyCrying | babyCrying | babyCrying | 3.2 s | babyCrying 0.98 | crying_sobbing 0.98, baby_crying 0.98, laughter 0.83 |
| esc50_babyCrying__1-211527-C-20.wav | babyCrying | babyCrying | babyCrying | 2.5 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 1.00, cat_meow 0.99 |
| esc50_babyCrying__1-22694-A-20.wav | babyCrying | babyCrying |  | 3.2 s | babyCrying 0.99 | baby_crying 0.99, crying_sobbing 0.99, fowl 0.58 |
| esc50_babyCrying__1-22694-B-20.wav | babyCrying | babyCrying | babyCrying | 1.8 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 1.00, gunshot_gunfire 0.30 |
| esc50_babyCrying__1-60997-A-20.wav | babyCrying | babyCrying | babyCrying | 1.8 s | babyCrying 0.98 | crying_sobbing 0.98, baby_crying 0.98, cat 0.74 |
| esc50_babyCrying__1-60997-B-20.wav | babyCrying | babyCrying |  | 1.8 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 0.99, mosquito_buzz 0.58 |
| esc50_babyCrying__2-107351-A-20.wav | babyCrying | babyCrying |  | 1.0 s | babyCrying 0.93 | cat_meow 0.98, cat 0.97, baby_crying 0.93 |
| esc50_babyCrying__2-107351-B-20.wav | babyCrying | babyCrying | babyCrying | 1.8 s | babyCrying 1.0 | baby_crying 1.00, crying_sobbing 1.00, baby_laughter 0.69 |
| fs_doorbell__81072.wav | doorbell | doorbell | doorbell | 1.8 s | doorbell 1.0 | door_bell 1.00, door 0.98, clock 0.78 |
| fs_doorbell__177875.wav | doorbell |  |  |  | bicycleBell 0.23 | rail_transport 0.52, telephone 0.51, train 0.46 |
| fs_doorbell__275629.wav | doorbell | bicycleBell |  |  | bicycleBell 0.98 | telephone_bell_ringing 1.00, telephone 0.99, bicycle_bell 0.98 |
| fs_doorbell__106270.wav | doorbell |  | bicycleBell |  | bicycleBell 0.81 | telephone_bell_ringing 1.00, telephone 1.00, ringtone 0.90 |
| fs_doorbell__168029.wav | doorbell | doorbell | doorbell | 2.5 s | doorbell 0.99 | door_bell 0.99, door 0.98, bell 0.63 |
| fs_doorbell__440870.wav | doorbell |  | bicycleBell |  | bicycleBell 0.43 | telephone 0.95, telephone_bell_ringing 0.95, ringtone 0.69 |
| fs_doorbell__410384.wav | doorbell | doorbell | bicycleBell | 1.8 s | doorbell 1.0, bicycleBell 0.41 | door_bell 1.00, door 1.00, bell 0.65 |
| fs_doorbell__330400.wav | doorbell |  |  |  | doorbell 0.22 | electric_shaver 0.93, glass_clink 0.66, power_tool 0.41 |
| fs_doorbell__455760.wav | doorbell | doorbell | doorbell | 1.8 s | doorbell 1.0 | door_bell 1.00, door 1.00, telephone 0.87 |
| fs_smokeAlarm__557484.wav | smokeAlarm | smokeAlarm |  | 2.5 s | smokeAlarm 1.0 | smoke_detector 1.00, cricket_chirp 0.74, insect 0.73 |
| fs_smokeAlarm__666761.wav | smokeAlarm | smokeAlarm | reversing, smokeAlarm | 2.5 s | smokeAlarm 0.96, reversing 0.74 | smoke_detector 0.96, bell 0.80, reverse_beeps 0.74 |
| fs_smokeAlarm__369848.wav | smokeAlarm | smokeAlarm | smokeAlarm | 1.8 s | smokeAlarm 0.99, reversing 0.27 | smoke_detector 0.99, beep 0.62, truck 0.30 |
| fs_smokeAlarm__155006.wav | smokeAlarm | smokeAlarm |  | 1.8 s | smokeAlarm 1.0 | smoke_detector 1.00, beep 0.71, truck 0.17 |
| fs_smokeAlarm__345497.wav | smokeAlarm | smokeAlarm | reversing | 1.8 s | smokeAlarm 0.99, reversing 0.54 | smoke_detector 0.99, beep 0.67, reverse_beeps 0.54 |
| fs_smokeAlarm__530094.wav | smokeAlarm | smokeAlarm | smokeAlarm, reversing | 3.2 s | smokeAlarm 0.92, reversing 0.39 | smoke_detector 0.92, truck 0.54, reverse_beeps 0.39 |
| librosa_negative_speech__198-209-0000.wav | negative:speech |  |  |  |  | speech 0.97, water 0.31, shout 0.31 |
| librosa_negative_speech__3436-172162-0000.wav | negative:speech |  |  |  |  | speech 0.98, water 0.40, insect 0.33 |
| librosa_negative_speech__5703-47212-0000.wav | negative:speech |  |  |  |  | speech 0.98, tick 0.34, tick_tock 0.31 |
| librosa_negative_music__147793__setuniman__sweet-waltz-0i-22mi.wav | negative:music |  |  |  | siren 0.21 | music 0.88, mallet_percussion 0.83, marimba_xylophone 0.82 |
| librosa_negative_music__442789__lena-orsa__happy-music-pistachio.wav | negative:music |  | siren |  | siren 0.41 | music 0.90, piano 0.86, keyboard_musical 0.82 |
| librosa_negative_music__Hungarian_Dance_number_5_-_Allegro_in_F_.wav | negative:music |  |  |  |  | bowed_string_instrument 0.96, cello 0.95, music 0.95 |
| librosa_negative_music__Karissa_Hobbs_-_Lets_Go_Fishin.wav | negative:music |  |  |  |  | music 0.95, plucked_string_instrument 0.94, speech 0.88 |
| librosa_negative_music__Kevin_MacLeod_-_P_I_Tchaikovsky_Dance_of.wav | negative:music |  | carHorn |  | carHorn 0.53 | music 0.88, marimba_xylophone 0.80, mallet_percussion 0.80 |
| librosa_negative_music__Kevin_MacLeod_-_Vibe_Ace.wav | negative:music |  |  |  |  | foghorn 0.93, mallet_percussion 0.84, music 0.82 |
| librosa_negative_music__admiralbob77_-_Choice_-_Drum-bass.wav | negative:music |  |  |  |  | music 0.76, guitar 0.73, plucked_string_instrument 0.68 |
| librosa_negative_music__sorohanro_-_solo-trumpet-06.wav | negative:music |  |  |  |  | trumpet 0.97, brass_instrument 0.92, music 0.81 |
| doorbell__Doorbell_cheap_dingdong.wav | doorbell |  | doorbell |  | doorbell 1.0 | door_bell 1.00, door 1.00, bell 0.66 |