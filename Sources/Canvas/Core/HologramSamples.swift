import Foundation

/// Built-in 3D scenes, in the same JSON the model writes, so there is something to look at without asking the model.
/// Made of the scene's own shapes only: no downloaded or third-party models.
public enum HologramSamples {
    public struct Sample: Identifiable, Sendable {
        public let title: String
        public let icon: String
        public let json: String
        public var id: String { title }
        public var scene: HologramScene? { HologramCore.parse(json) }
    }

    public static let all: [Sample] = [
        Sample(title: "3D cat", icon: "cat", json: cat),
        Sample(title: "Christmas tree", icon: "tree", json: christmasTree),
        Sample(title: "Inference tower", icon: "square.stack.3d.up", json: inferenceTower),
        Sample(title: "Chess pieces", icon: "crown", json: chess),
        Sample(title: "Crystals", icon: "diamond", json: crystals),
        Sample(title: "Desk lamp and chair", icon: "lamp.desk", json: lampAndChair),
    ]

    /// The tree with presents round its foot.
    public static let christmasTree = """
    {"title":"Christmas tree","mood":"dark","spin":0.03,"objects":[
    {"kind":"tree","pos":[0,0.45,0],"size":[0.74,0.9,0.74],"color":"green"},
    {"kind":"box","pos":[0.27,0.045,0.17],"size":[0.12,0.09,0.1],"rot":[0,24,0],"color":"#FC43F5"},
    {"kind":"box","pos":[0.27,0.046,0.17],"size":[0.022,0.093,0.104],"rot":[0,24,0],"color":"#FFDF34"},
    {"kind":"box","pos":[0.27,0.046,0.17],"size":[0.124,0.093,0.02],"rot":[0,24,0],"color":"#FFDF34"},
    {"kind":"box","pos":[-0.25,0.035,0.22],"size":[0.13,0.07,0.09],"rot":[0,-32,0],"color":"#75E802"},
    {"kind":"box","pos":[-0.25,0.036,0.22],"size":[0.02,0.073,0.094],"rot":[0,-32,0],"color":"red"},
    {"kind":"box","pos":[0.02,0.03,0.34],"size":[0.09,0.06,0.08],"rot":[0,8,0],"color":"#FFDF34"},
    {"kind":"box","pos":[0.02,0.031,0.34],"size":[0.016,0.063,0.084],"rot":[0,8,0],"color":"#CC00CC"},
    {"kind":"box","pos":[-0.3,0.05,-0.18],"size":[0.1,0.1,0.1],"rot":[0,15,0],"color":"red"},
    {"kind":"box","pos":[-0.3,0.051,-0.18],"size":[0.018,0.103,0.104],"rot":[0,15,0],"color":"white"}
    ]}
    """

    /// A ginger cat standing side on, about a third of the stage tall, turning slowly. It faces +x.
    public static let cat = """
    {"title":"Cat","mood":"sunset","spin":0.04,"objects":[
    {"kind":"sphere","pos":[0,0.17,0],"size":[0.42,0.2,0.22],"color":"ginger"},
    {"kind":"sphere","pos":[0.13,0.17,0],"size":[0.14,0.15,0.16],"color":"cream"},
    {"kind":"cylinder","pos":[0.13,0.07,0.07],"size":[0.05,0.14,0.05],"color":"ginger"},
    {"kind":"cylinder","pos":[0.13,0.07,-0.07],"size":[0.05,0.14,0.05],"color":"ginger"},
    {"kind":"cylinder","pos":[-0.13,0.07,0.07],"size":[0.05,0.14,0.05],"color":"ginger"},
    {"kind":"cylinder","pos":[-0.13,0.07,-0.07],"size":[0.05,0.14,0.05],"color":"ginger"},
    {"kind":"sphere","pos":[0.24,0.27,0],"size":[0.18,0.16,0.17],"color":"ginger"},
    {"kind":"cone","pos":[0.24,0.36,0.05],"size":[0.06,0.08,0.045],"rot":[15,0,0],"color":"ginger"},
    {"kind":"cone","pos":[0.24,0.36,-0.05],"size":[0.06,0.08,0.045],"rot":[-15,0,0],"color":"ginger"},
    {"kind":"cone","pos":[0.245,0.355,0.05],"size":[0.03,0.05,0.02],"rot":[15,0,0],"color":"pink"},
    {"kind":"cone","pos":[0.245,0.355,-0.05],"size":[0.03,0.05,0.02],"rot":[-15,0,0],"color":"pink"},
    {"kind":"sphere","pos":[0.315,0.29,0.035],"size":0.028,"color":"#7CFC00","glow":true},
    {"kind":"sphere","pos":[0.315,0.29,-0.035],"size":0.028,"color":"#7CFC00","glow":true},
    {"kind":"sphere","pos":[0.333,0.258,0],"size":0.022,"color":"pink"},
    {"kind":"cylinder","pos":[0.32,0.252,0.065],"size":[0.004,0.11,0.004],"rot":[80,0,0],"color":"white"},
    {"kind":"cylinder","pos":[0.32,0.252,0.065],"size":[0.004,0.11,0.004],"rot":[100,0,0],"color":"white"},
    {"kind":"cylinder","pos":[0.32,0.252,-0.065],"size":[0.004,0.11,0.004],"rot":[80,0,0],"color":"white"},
    {"kind":"cylinder","pos":[0.32,0.252,-0.065],"size":[0.004,0.11,0.004],"rot":[100,0,0],"color":"white"},
    {"kind":"torus","pos":[-0.22,0.27,0],"size":0.24,"tube":0.17,"arc":160,"rot":[-90,0,110],"color":"ginger"}
    ]}
    """

    /// The model at work: six layer plates stacked on a base round a glowing core, small tokens circling each gap and
    /// hopping a layer up and back, two bright tokens handing on up the full height (a float is at most 0.3 high), and the
    /// answer lit at the top.
    public static let inferenceTower = """
    {"title":"Inference tower","mood":"night","spin":0.03,"objects":[
    {"kind":"box","pos":[0,0.02,0],"size":[0.7,0.04,0.7],"color":"#2A2030"},
    {"kind":"cylinder","pos":[0,0.36,0],"size":[0.05,0.64,0.05],"color":"#FF00FF","glow":true},
    {"kind":"box","pos":[0,0.1,0],"size":[0.46,0.035,0.46],"color":"#E6B8FF"},
    {"kind":"box","pos":[0,0.2,0],"size":[0.46,0.035,0.46],"color":"#FF69B4"},
    {"kind":"box","pos":[0,0.3,0],"size":[0.46,0.035,0.46],"color":"#E6B8FF"},
    {"kind":"box","pos":[0,0.4,0],"size":[0.46,0.035,0.46],"color":"#FF69B4"},
    {"kind":"box","pos":[0,0.5,0],"size":[0.46,0.035,0.46],"color":"#E6B8FF"},
    {"kind":"box","pos":[0,0.6,0],"size":[0.46,0.035,0.46],"color":"#FF69B4"},
    {"kind":"sphere","pos":[0.34,0.15,0],"size":0.04,"color":"#FFFFFF","glow":true,"orbit":0.22,"bob":0.1},
    {"kind":"sphere","pos":[-0.34,0.25,0],"size":0.04,"color":"#FF69B4","glow":true,"orbit":0.18,"bob":0.1},
    {"kind":"sphere","pos":[0,0.35,0.34],"size":0.04,"color":"#FFFFFF","glow":true,"orbit":0.26,"bob":0.1},
    {"kind":"sphere","pos":[0,0.45,-0.34],"size":0.04,"color":"#E6B8FF","glow":true,"orbit":0.2,"bob":0.1},
    {"kind":"sphere","pos":[0.24,0.55,0.24],"size":0.04,"color":"#FFFFFF","glow":true,"orbit":0.3,"bob":0.1},
    {"kind":"sphere","pos":[0.3,0.06,0.3],"size":0.06,"color":"#FFFFFF","glow":true,"orbit":0.1,"bob":0.3},
    {"kind":"sphere","pos":[0.3,0.36,0.3],"size":0.06,"color":"#FFFFFF","glow":true,"orbit":0.1,"bob":0.3},
    {"kind":"sphere","pos":[0,0.72,0],"size":0.1,"color":"#FFE9FA","glow":true},
    {"kind":"torus","pos":[0,0.72,0],"size":0.2,"tube":0.06,"rot":[70,0,0],"color":"#FF00FF","spin":0.2}
    ]}
    """

    public static let chess = """
    {"title":"Chess pieces","mood":"day","spin":0.03,"objects":[
    {"kind":"box","pos":[0,0.02,0],"size":[1.4,0.04,1.0],"color":"#5D3A1A"},
    {"kind":"cylinder","pos":[-0.4,0.065,-0.15],"size":[0.18,0.05,0.18],"color":"ivory"},
    {"kind":"cone","pos":[-0.4,0.25,-0.15],"size":[0.13,0.32,0.13],"color":"ivory"},
    {"kind":"sphere","pos":[-0.4,0.42,-0.15],"size":0.1,"color":"ivory"},
    {"kind":"box","pos":[-0.4,0.51,-0.15],"size":[0.025,0.1,0.025],"color":"ivory"},
    {"kind":"box","pos":[-0.4,0.52,-0.15],"size":[0.07,0.025,0.025],"color":"ivory"},
    {"kind":"cylinder","pos":[-0.1,0.065,0.1],"size":[0.17,0.05,0.17],"color":"black"},
    {"kind":"cone","pos":[-0.1,0.22,0.1],"size":[0.12,0.28,0.12],"color":"black"},
    {"kind":"sphere","pos":[-0.1,0.37,0.1],"size":0.09,"color":"black"},
    {"kind":"torus","pos":[-0.1,0.41,0.1],"size":0.09,"tube":0.3,"color":"gold"},
    {"kind":"cylinder","pos":[0.2,0.065,-0.2],"size":[0.16,0.05,0.16],"color":"ivory"},
    {"kind":"cylinder","pos":[0.2,0.17,-0.2],"size":[0.12,0.18,0.12],"color":"ivory"},
    {"kind":"box","pos":[0.2,0.28,-0.2],"size":[0.15,0.05,0.15],"color":"ivory"},
    {"kind":"cylinder","pos":[0.45,0.065,0.15],"size":[0.15,0.05,0.15],"color":"black"},
    {"kind":"cone","pos":[0.45,0.18,0.15],"size":[0.1,0.22,0.1],"color":"black"},
    {"kind":"sphere","pos":[0.45,0.3,0.15],"size":[0.07,0.09,0.07],"color":"black"},
    {"kind":"cylinder","pos":[0.1,0.06,0.3],"size":[0.12,0.04,0.12],"color":"ivory"},
    {"kind":"sphere","pos":[0.1,0.15,0.3],"size":0.09,"color":"ivory"},
    {"kind":"cylinder","pos":[-0.35,0.06,0.3],"size":[0.12,0.04,0.12],"color":"black"},
    {"kind":"sphere","pos":[-0.35,0.15,0.3],"size":0.09,"color":"black"}
    ]}
    """

    public static let crystals = """
    {"title":"Crystals","mood":"night","spin":0.03,"objects":[
    {"kind":"sphere","pos":[0,0.03,0],"size":[0.9,0.12,0.6],"color":"#3B3B46"},
    {"kind":"pyramid","pos":[0,0.25,0],"size":[0.14,0.46,0.14],"color":"amethyst"},
    {"kind":"pyramid","pos":[0.16,0.18,0.06],"size":[0.1,0.32,0.1],"rot":[10,0,-20],"color":"crystal","glow":true},
    {"kind":"pyramid","pos":[-0.17,0.17,0.04],"size":[0.1,0.3,0.1],"rot":[-8,30,22],"color":"amethyst"},
    {"kind":"pyramid","pos":[0.05,0.14,0.18],"size":[0.08,0.24,0.08],"rot":[25,0,-5],"color":"ice"},
    {"kind":"pyramid","pos":[-0.06,0.13,-0.16],"size":[0.08,0.22,0.08],"rot":[-25,15,8],"color":"violet"},
    {"kind":"pyramid","pos":[0.3,0.1,-0.06],"size":[0.07,0.18,0.07],"rot":[0,0,-35],"color":"emerald","glow":true},
    {"kind":"pyramid","pos":[-0.32,0.09,-0.05],"size":[0.06,0.16,0.06],"rot":[0,0,38],"color":"crystal"},
    {"kind":"sphere","pos":[0,0.62,0],"size":0.05,"color":"lavender","glow":true,"bob":0.04}
    ]}
    """

    public static let lampAndChair = """
    {"title":"Desk lamp and chair","mood":"dark","spin":0.03,"objects":[
    {"kind":"box","pos":[0.3,0.3,0],"size":[0.6,0.03,0.4],"color":"wood"},
    {"kind":"cylinder","pos":[0.04,0.145,-0.17],"size":[0.03,0.29,0.03],"color":"wood"},
    {"kind":"cylinder","pos":[0.56,0.145,-0.17],"size":[0.03,0.29,0.03],"color":"wood"},
    {"kind":"cylinder","pos":[0.04,0.145,0.17],"size":[0.03,0.29,0.03],"color":"wood"},
    {"kind":"cylinder","pos":[0.56,0.145,0.17],"size":[0.03,0.29,0.03],"color":"wood"},
    {"kind":"cylinder","pos":[0.45,0.322,-0.08],"size":[0.12,0.015,0.12],"color":"black"},
    {"kind":"cylinder","pos":[0.42,0.4,-0.08],"size":[0.015,0.17,0.015],"rot":[0,0,20],"color":"silver"},
    {"kind":"cylinder","pos":[0.34,0.505,-0.08],"size":[0.015,0.115,0.015],"rot":[0,0,63],"color":"silver"},
    {"kind":"cone","pos":[0.27,0.5,-0.08],"size":[0.1,0.09,0.1],"rot":[0,0,-30],"color":"red"},
    {"kind":"sphere","pos":[0.25,0.47,-0.08],"size":0.04,"color":"#FFF3C0","glow":true},
    {"kind":"box","pos":[-0.35,0.17,0.05],"size":[0.3,0.03,0.3],"color":"#2F7BFF"},
    {"kind":"cylinder","pos":[-0.48,0.08,-0.08],"size":[0.025,0.16,0.025],"color":"silver"},
    {"kind":"cylinder","pos":[-0.22,0.08,-0.08],"size":[0.025,0.16,0.025],"color":"silver"},
    {"kind":"cylinder","pos":[-0.48,0.08,0.18],"size":[0.025,0.16,0.025],"color":"silver"},
    {"kind":"cylinder","pos":[-0.22,0.08,0.18],"size":[0.025,0.16,0.025],"color":"silver"},
    {"kind":"cylinder","pos":[-0.48,0.28,-0.09],"size":[0.025,0.22,0.025],"color":"silver"},
    {"kind":"cylinder","pos":[-0.22,0.28,-0.09],"size":[0.025,0.22,0.025],"color":"silver"},
    {"kind":"box","pos":[-0.35,0.34,-0.09],"size":[0.3,0.12,0.025],"color":"#2F7BFF"}
    ]}
    """
}
