@{
    Severity     = @('Error', 'Warning')
    ExcludeRules = @(
        # A desktop app: status goes to the window, and functions are named for readability
        'PSAvoidUsingWriteHost',
        'PSUseApprovedVerbs',
        'PSUseShouldProcessForStateChangingFunctions',
        'PSUseSingularNouns',
        # Script-scope state is shared with WPF event handlers on purpose
        'PSAvoidGlobalVars'
    )
}
