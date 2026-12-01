"""The 80 Everyday classes and where each one comes from.

Exactly 80 classes on purpose: Ultralytics pads the Core ML class axis to a multiple of 80 (an Apple
NMS bug workaround), so 80 real names means no dummy labels on the phone.

Each entry: our label -> (Open Images V7 boxable names merged into it, LVIS v1 category names merged
into it, COCO name the phone's YOLO11m uses for it or None).
"""

from __future__ import annotations

BIRDS = ["Bird", "Magpie", "Woodpecker", "Blue jay", "Ostrich", "Penguin", "Raven", "Chicken", "Eagle", "Owl",
         "Duck", "Canary", "Goose", "Swan", "Falcon", "Parrot", "Sparrow", "Turkey"]

# label: (open images names, lvis names, coco name)
CLASSES: dict[str, tuple[list[str], list[str], str | None]] = {
    # people and animals
    "person": (["Person", "Man", "Woman", "Boy", "Girl"], ["person", "baby", "girl", "boy", "man", "woman"], "person"),
    "dog": (["Dog"], ["dog"], "dog"),
    "cat": (["Cat"], ["cat"], "cat"),
    "bird": (BIRDS, ["bird", "pigeon", "duck", "seagull", "parakeet", "parrot"], "bird"),
    # street and shops
    "car": (["Car", "Limousine", "Van", "Taxi"], ["car_(automobile)", "cab_(taxi)", "minivan", "police_cruiser"], "car"),
    "bus": (["Bus"], ["bus_(vehicle)", "school_bus"], "bus"),
    "truck": (["Truck"], ["truck", "pickup_truck", "trailer_truck"], "truck"),
    "bicycle": (["Bicycle"], ["bicycle"], "bicycle"),
    "motorcycle": (["Motorcycle"], ["motorcycle"], "motorcycle"),
    "traffic light": (["Traffic light"], ["traffic_light"], "traffic light"),
    "traffic sign": (["Traffic sign"], ["street_sign"], None),
    "stop sign": (["Stop sign"], ["stop_sign"], "stop sign"),
    "street light": (["Street light"], ["streetlight", "lamppost"], None),
    "bench": (["Bench"], ["bench"], "bench"),
    "trash can": (["Waste container"], ["trash_can"], None),
    "fire hydrant": (["Fire hydrant"], ["fireplug"], "fire hydrant"),
    "wheelchair": (["Wheelchair"], ["wheelchair"], None),
    "stairs": (["Stairs"], [], None),
    "door": (["Door"], ["door"], None),
    "door handle": (["Door handle"], ["doorknob"], None),
    "window": (["Window"], [], None),
    "cart": (["Cart"], ["shopping_cart", "cart"], None),
    # furniture and home
    "chair": (["Chair"], ["chair", "armchair", "folding_chair", "highchair", "rocking_chair"], "chair"),
    "couch": (["Couch", "Sofa bed", "Loveseat", "Studio couch"], ["sofa", "sofa_bed", "loveseat"], "couch"),
    "bed": (["Bed", "Infant bed"], ["bed", "bunk_bed", "crib"], "bed"),
    "table": (["Table", "Coffee table", "Kitchen & dining room table", "Desk"],
              ["table", "dining_table", "coffee_table", "desk", "kitchen_table"], "dining table"),
    "shelf": (["Shelf"], ["shelf"], None),
    "bookcase": (["Bookcase"], ["bookcase"], None),
    "cabinet": (["Cabinetry", "Cupboard", "Bathroom cabinet", "Chest of drawers", "Filing cabinet", "Wardrobe",
                 "Nightstand"], ["cabinet", "cupboard", "chest_of_drawers_(furniture)", "wardrobe", "nightstand",
                                 "dresser", "file_cabinet"], None),
    "lamp": (["Lamp"], ["lamp", "table_lamp", "floor_lamp"], None),
    "light switch": (["Light switch"], ["light_switch"], None),
    "mirror": (["Mirror"], ["mirror"], None),
    "clock": (["Clock", "Alarm clock", "Digital clock", "Wall clock"], ["clock", "alarm_clock", "wall_clock"], "clock"),
    "vase": (["Vase"], ["vase"], "vase"),
    "houseplant": (["Houseplant"], [], "potted plant"),
    "sculpture": (["Sculpture", "Bust", "Bronze sculpture"], ["statue_(sculpture)", "sculpture", "figurine", "bust"], None),
    # kitchen and bathroom
    "sink": (["Sink"], ["sink"], "sink"),
    "toilet": (["Toilet"], ["toilet"], "toilet"),
    "bathtub": (["Bathtub"], ["bathtub"], None),
    "tap": (["Tap"], ["faucet"], None),
    "towel": (["Towel"], ["towel", "dishtowel", "paper_towel"], None),
    "toilet paper": (["Toilet paper"], ["toilet_tissue"], None),
    "refrigerator": (["Refrigerator"], ["refrigerator"], "refrigerator"),
    "microwave": (["Microwave oven"], ["microwave_oven"], "microwave"),
    "oven": (["Oven"], ["oven"], "oven"),
    "stove": (["Gas stove"], ["stove"], None),
    "kettle": (["Kettle"], ["kettle", "teakettle"], None),
    "washing machine": (["Washing machine"], ["automatic_washer"], None),
    "fan": (["Mechanical fan", "Ceiling fan"], ["fan"], None),
    "bottle": (["Bottle"], ["bottle", "water_bottle", "beer_bottle", "wine_bottle"], "bottle"),
    "cup": (["Mug", "Coffee cup"], ["mug", "cup", "Dixie_cup", "teacup"], "cup"),
    "wine glass": (["Wine glass"], ["wineglass"], "wine glass"),
    "bowl": (["Bowl", "Mixing bowl"], ["bowl", "mixing_bowl", "soup_bowl"], "bowl"),
    "plate": (["Plate", "Platter", "Saucer"], ["plate", "platter", "saucer"], None),
    "knife": (["Knife", "Kitchen knife"], ["knife", "steak_knife"], "knife"),
    "fork": (["Fork"], ["fork"], "fork"),
    "spoon": (["Spoon"], ["spoon"], "spoon"),
    # electronics
    "television": (["Television"], ["television_set"], "tv"),
    "laptop": (["Laptop"], ["laptop_computer"], "laptop"),
    "computer monitor": (["Computer monitor"], ["monitor_(computer_equipment) computer_monitor"], None),
    "computer keyboard": (["Computer keyboard"], ["computer_keyboard"], "keyboard"),
    "computer mouse": (["Computer mouse"], ["mouse_(computer_equipment)"], "mouse"),
    "mobile phone": (["Mobile phone"], ["cellular_telephone"], "cell phone"),
    "tablet": (["Tablet computer"], ["tablet_computer"], None),
    "remote control": (["Remote control"], ["remote_control"], "remote"),
    "headphones": (["Headphones"], ["earphone", "headset"], None),
    # personal items
    "glasses": (["Glasses"], ["spectacles"], None),
    "sunglasses": (["Sunglasses"], ["sunglasses"], None),
    "watch": (["Watch"], ["watch"], None),
    "handbag": (["Handbag"], ["handbag", "clutch_bag", "shoulder_bag"], "handbag"),
    "backpack": (["Backpack"], ["backpack"], "backpack"),
    "suitcase": (["Suitcase", "Briefcase"], ["suitcase", "briefcase"], "suitcase"),
    "umbrella": (["Umbrella"], ["umbrella"], "umbrella"),
    "wallet": ([], ["wallet"], None),
    "key": ([], ["key"], None),
    "coin": (["Coin"], ["coin", "penny_(coin)"], None),
    "pen": (["Pen"], ["pen", "ballpoint_pen", "marker"], None),
    "book": (["Book"], ["book"], "book"),
    "scissors": (["Scissors"], ["scissors"], "scissors"),
    "box": (["Box"], ["carton", "box"], None),
}

NAMES: list[str] = list(CLASSES)
assert len(NAMES) == 80, len(NAMES)

# Classes Open Images has no boxes for: their images come from LVIS v1 (COCO 2017 photos).
LVIS_SOURCED = ["wallet", "key"]
# LVIS categories whose images we also pull in (besides wallet and key), to add earbuds and phone-sized things.
LVIS_EXTRA_SEEDS = ["earphone", "headset", "bench", "scissors", "remote_control", "towel", "toilet_tissue", "stop_sign"]
