#if os(Windows)
    import CHoverWin

    /// The output chosen in Windows' settings, with the level of the taskbar's slider.
    struct DefaultSoundOutput: SoundOutput {
        /// Nil when the PC has no sound output.
        init?() { guard hv_volume() >= 0 else { return nil } }

        var level: Int? {
            let v = hv_volume()
            return v < 0 ? nil : Int((v * 100).rounded())
        }
        var muted: Bool? {
            let m = hv_muted()
            return m < 0 ? nil : m == 1
        }
        func set(level: Int) { hv_set_volume(Float(level) / 100) }
        func set(muted: Bool) { hv_set_muted(muted) }
    }
#endif
