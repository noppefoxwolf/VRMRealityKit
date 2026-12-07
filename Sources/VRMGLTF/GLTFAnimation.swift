import Foundation

public enum GLTFAnimationInterpolation: String, Sendable, Equatable, Codable {
    case linear = "LINEAR"
    case step = "STEP"
    case cubicSpline = "CUBICSPLINE"
}

public enum GLTFAnimationTargetPath: String, Sendable, Equatable, Codable {
    case translation
    case rotation
    case scale
    case weights
}

public struct GLTFAnimationChannelTarget: Sendable, Equatable, Codable {
    public let node: Int?
    public let path: GLTFAnimationTargetPath

    public init(node: Int?, path: GLTFAnimationTargetPath) {
        self.node = node
        self.path = path
    }
}

public struct GLTFAnimationChannel: Sendable, Equatable, Codable {
    public let sampler: Int
    public let target: GLTFAnimationChannelTarget

    public init(sampler: Int, target: GLTFAnimationChannelTarget) {
        self.sampler = sampler
        self.target = target
    }
}

public struct GLTFAnimationSampler: Sendable, Equatable, Codable {
    public let input: Int
    public let interpolation: GLTFAnimationInterpolation
    public let output: Int

    public init(
        input: Int,
        interpolation: GLTFAnimationInterpolation = .linear,
        output: Int
    ) {
        self.input = input
        self.interpolation = interpolation
        self.output = output
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        input = try c.decode(Int.self, forKey: .input)
        interpolation = try c.decodeIfPresent(GLTFAnimationInterpolation.self, forKey: .interpolation) ?? .linear
        output = try c.decode(Int.self, forKey: .output)
    }
}

public struct GLTFAnimation: Sendable, Equatable, Codable {
    public let name: String?
    public let channels: [GLTFAnimationChannel]
    public let samplers: [GLTFAnimationSampler]

    public init(
        name: String? = nil,
        channels: [GLTFAnimationChannel] = [],
        samplers: [GLTFAnimationSampler] = []
    ) {
        self.name = name
        self.channels = channels
        self.samplers = samplers
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decodeIfPresent(String.self, forKey: .name)
        channels = try c.decodeIfPresent([GLTFAnimationChannel].self, forKey: .channels) ?? []
        samplers = try c.decodeIfPresent([GLTFAnimationSampler].self, forKey: .samplers) ?? []
    }
}
