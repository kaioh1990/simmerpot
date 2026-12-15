enum Features {
    #if SIMMERPOT_DIRECT_MODE
    static let directConnection = true
    #else
    static let directConnection = false
    #endif
}
