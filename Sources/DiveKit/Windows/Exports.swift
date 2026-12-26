#if os(Windows)
    // Every file of the module sees the Apple names, those that import only Foundation too.
    @_exported import MacCompat
#endif
