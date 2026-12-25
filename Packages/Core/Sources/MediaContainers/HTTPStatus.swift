import Core

extension LiveRemuxSession.SessionFailure: HTTPStatusCarrying {
    public var httpStatus: Int? {
        if case .refused(let status) = self { status } else { nil }
    }
}

extension ByteRangeFailure: HTTPStatusCarrying {
    public var httpStatus: Int? {
        if case .badStatus(let status) = self { status } else { nil }
    }
}
