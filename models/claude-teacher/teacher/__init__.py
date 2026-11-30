"""Claude as teacher: photos -> open-vocabulary YOLO training set.

A  NAME    Claude lists every visible object (structured JSON).
B  GROUND  YOLOE draws a box for each name (text prompts).
C  VERIFY  Claude checks the crops (yes / no / it's actually X).
D  WRITE   YOLO dataset + per-image JSON with Claude's raw answers.
E  COST    every call's usage tokens and the running $ cost.
"""
