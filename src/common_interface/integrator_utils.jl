# Pass changes of `u` or of the right-hand side that were made between steps and flagged with
# `derivative_discontinuity!` (or `u_modified!`) to the solver before it takes the next step
function handle_pending_modifications!(integrator::AbstractSundialsIntegrator)
    if failed_brown_initialization(integrator)
        integrator.u_modified && !isempty(integrator.mem) || return false
        tout = isempty(integrator.opts.tstops) ? integrator.t : next_stop_time(integrator)
        initialize_brown_restart!(integrator, tout == integrator.t ? nothing : tout) || return false
        integrator.sol = SciMLBase.solution_new_retcode(integrator.sol, ReturnCode.Default)
        if isempty(integrator.sol.t) && integrator.opts.save_start
            uType = typeof(integrator.sol.prob.u0)
            save_value!(integrator.sol.u, integrator.u, uType, integrator.opts.save_idxs)
            push!(integrator.sol.t, integrator.t)
            integrator.opts.dense && save_derivative!(integrator, uType)
            record_discrete_start!(integrator)
        end
        return true
    end
    if integrator.u_modified
        handle_callback_modifiers!(integrator)
        integrator.u_modified = false
    end
    return true
end

function handle_callbacks!(integrator)
    discrete_callbacks = integrator.opts.callback.discrete_callbacks
    continuous_callbacks = integrator.opts.callback.continuous_callbacks
    atleast_one_callback = false

    continuous_modified = false
    discrete_modified = false
    saved_in_cb = false
    if !(continuous_callbacks isa Tuple{})
        time, upcrossing,
            event_occurred,
            event_idx,
            idx,
            counter = DiffEqBase.find_first_continuous_callback(
            integrator,
            continuous_callbacks...
        )
        if event_occurred
            integrator.event_last_time = idx
            integrator.vector_event_last_time = event_idx
            continuous_modified,
                saved_in_cb = DiffEqBase.apply_callback!(
                integrator,
                continuous_callbacks[idx],
                time,
                upcrossing,
                event_idx
            )
        else
            integrator.event_last_time = 0
            integrator.vector_event_last_time = 1
        end
    end
    if !(discrete_callbacks isa Tuple{})
        discrete_modified,
            saved_in_cb = DiffEqBase.apply_discrete_callback!(
            integrator,
            discrete_callbacks...
        )
    end

    integrator.u_modified = continuous_modified || discrete_modified
    if integrator.u_modified
        handle_callback_modifiers!(integrator)
    end

    if !saved_in_cb
        savevalues!(integrator)
    end

    return integrator.u_modified = false
end

"""
    Sundials.save_discrete_state!(sys, integrator, i, finalizing)

Record metadata for a saved state in a solution with discrete parameter
history. Extend this method for the symbolic index provider `sys`. The
default does nothing.

Sundials calls this hook after each append by `savevalues!`, including
repeated saves at the same time. The saved time `integrator.sol.t[i]` can
differ from `integrator.t` for interpolated saves. The flag `finalizing`
is true for saves inside finalizers and for the automatic endpoint append.
The initial state has a separate [`save_discrete_start!`](@ref) hook.
On a restart with `erase_sol = false`, the hook receives `i = nothing`
before restarting callbacks.

Copy any live parameter values needed to interpret slot `i` before returning.
Do not modify the integrator or issue more saves from this hook.
"""
save_discrete_state!(sys, integrator, i, finalizing) = nothing

"""
    Sundials.save_discrete_start!(sys, integrator)

Record metadata for the first state written by `save_start = true`.
Extend this method for a symbolic index provider `sys` that needs the
parameters in effect before callback initialization. The default does nothing.

For solutions with a discrete parameter history, Sundials calls this hook
with slot one available on `init` and on a restart with `erase_sol = true`,
even when `reinit_callbacks = false`. It does not sample any clock.
A retained restart uses [`save_discrete_state!`](@ref) with `i = nothing` instead.

Copy any values you retain. Do not modify the integrator or issue more saves.
"""
save_discrete_start!(sys, integrator) = nothing

@inline function record_discrete_start!(integrator)
    sol = integrator.sol
    hasfield(typeof(sol), :discretes) && sol.discretes !== nothing || return nothing
    save_discrete_start!(SciMLBase.get_root_indp(sol.prob), integrator)
    return nothing
end

"""
    Sundials.cvode_native_clock(sys, ps)

Return `true` if the provider and parameter values accept CVODE's native
`Float64` time span when allocating discrete parameter history. CVODE
uses that precision for state saves even when the problem uses `Float32`.

The default is `false`. The problem's time type then determines the
precision of `saveat`, `tstops` and the provider's time span. Both restart
endpoints must be representable on that clock. Use a `Float64` problem
span to resolve closer times.
"""
cvode_native_clock(sys, ps) = false

@inline function record_discrete_state!(
        integrator, i = lastindex(integrator.sol.t);
        finalizing = integrator.opts.finalizing
    )
    sol = integrator.sol
    hasfield(typeof(sol), :discretes) && sol.discretes !== nothing || return nothing
    save_discrete_state!(SciMLBase.get_root_indp(sol.prob), integrator, i, finalizing)
    return nothing
end

function DiffEqBase.savevalues!(
        integrator::AbstractSundialsIntegrator,
        force_save = false
    )::Tuple{Bool, Bool}
    saved, savedexactly = false, false
    !integrator.opts.save_on && return saved, savedexactly
    failed_brown_initialization(integrator) && return saved, savedexactly
    uType = typeof(integrator.sol.prob.u0)
    if uType <: Number
        # A scalar state may save a scalar or a collection (`save_idxs = [1]`);
        # the initial save allocates the representation, so dispatch on the
        # element type of the solution storage.
        uType = eltype(integrator.sol.u)
    end
    # The call to first is an overload of Base.first implemented in DataStructures
    while !isempty(integrator.opts.saveat) &&
            first(integrator.opts.saveat) <= integrator.tdir * integrator.t
        saved = true
        curt = integrator.tdir * pop!(integrator.opts.saveat)
        tmp = integrator(curt)
        save_value!(
            integrator.sol.u, tmp, uType,
            integrator.opts.save_idxs, false
        )
        push!(integrator.sol.t, curt)
        if integrator.opts.dense
            tmp = integrator(curt, Val{1})
            save_value!(
                integrator.sol.interp.du, tmp, uType,
                integrator.opts.save_idxs, false
            )
        end
        record_discrete_state!(integrator)
    end

    if force_save || integrator.opts.save_everystep ||
            (
            integrator.opts.save_everystep && (
                isempty(integrator.sol.t) ||
                    (integrator.t !== integrator.sol.t[end])
            )
        )
        saved = true
        save_value!(
            integrator.sol.u, integrator.u, uType,
            integrator.opts.save_idxs
        )
        push!(integrator.sol.t, integrator.t)
        if integrator.opts.dense
            save_derivative!(integrator, uType)
            save_native_step!(integrator.sol.interp, integrator, uType)
        end
        record_discrete_state!(integrator)
    end
    savedexactly = !isempty(integrator.sol.t) && last(integrator.sol.t) == integrator.t
    return saved, savedexactly
end

@inline function save_derivative!(integrator::AbstractSundialsIntegrator, uType)
    make_copy = !(integrator isa Union{CVODEIntegrator, ARKODEIntegrator})
    return save_value!(
        integrator.sol.interp.du, DiffEqBase.get_du(integrator), uType,
        integrator.opts.save_idxs, make_copy
    )
end

function save_value!(save_array, val, ::Type{<:Number}, save_idxs, make_copy::Bool = true)
    return push!(save_array, first(val))
end
function save_value!(
        save_array,
        val,
        ::Type{<:AbstractArray},
        save_idxs,
        make_copy::Bool = true
    )
    save = if save_idxs !== nothing
        val[save_idxs]
    else
        make_copy ? copy(val) : val
    end
    return push!(save_array, save)
end

function handle_callback_modifiers!(integrator::CVODEIntegrator)
    return CVodeReInit(integrator.mem, integrator.t, integrator.u_nvec)
end

# Dispatch for ARKStep (implicit methods)
function handle_callback_modifiers!(
        integrator::ARKODEIntegrator{
            N,
            pType,
            solType,
            algType,
            fType,
            UFType,
            JType,
            oType,
            LStype,
            Atype,
            MLStype,
            Mtype,
            CallbackCacheType,
            ARKStepMem,
        }
    ) where {
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType,
    }
    return ARKStepReInit(
        integrator.mem, integrator.cfj2, integrator.cfj1,
        integrator.t, integrator.u_nvec
    )
end

# Dispatch for ERKStep (explicit methods)
function handle_callback_modifiers!(
        integrator::ARKODEIntegrator{
            N,
            pType,
            solType,
            algType,
            fType,
            UFType,
            JType,
            oType,
            LStype,
            Atype,
            MLStype,
            Mtype,
            CallbackCacheType,
            ERKStepMem,
        }
    ) where {
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType,
    }
    # ERKStepReInit only takes one function (explicit RHS)
    return ERKStepReInit(integrator.mem, integrator.cfj1, integrator.t, integrator.u_nvec)
end

"""
    IDAReinit!(integrator)

The `integrator` object keeps a shadow copy of `u`, `du` and `t`. If these are
modified, this function needs to be called in order to update the solver's
internal datastructures to re-gain consistency.
"""
function IDAReinit!(integrator::IDAIntegrator)
    flag = IDAReInit(integrator.mem, integrator.t, integrator.u_nvec, integrator.du_nvec)
    integrator.u_modified = false
    return flag
end

function handle_callback_modifiers!(integrator::IDAIntegrator, callback_initializealg = nothing)
    # Implicitly does IDAReinit!
    # Use callback's initialization algorithm if provided, otherwise use integrator's
    initializealg = isnothing(callback_initializealg) ? integrator.initializealg : callback_initializealg
    return SciMLBase.initialize_dae!(integrator, initializealg)
end

function DiffEqBase.add_tstop!(integrator::AbstractSundialsIntegrator, t)
    integrator.tdir * (t - integrator.t) < 0 &&
        error("Tried to add a tstop that is behind the current time. This is strictly forbidden")
    return push!(integrator.opts.tstops, integrator.tdir * t)
end

function DiffEqBase.add_saveat!(integrator::AbstractSundialsIntegrator, t)
    integrator.tdir * (t - integrator.t) < 0 &&
        error("Tried to add a saveat that is behind the current time. This is strictly forbidden")
    return push!(integrator.opts.saveat, integrator.tdir * t)
end

DiffEqBase.get_tmp_cache(integrator::AbstractSundialsIntegrator) = (integrator.tmp,)

@inline function SciMLBase.derivative_discontinuity!(integrator::AbstractSundialsIntegrator, bool::Bool)
    return integrator.u_modified = bool
end

function DiffEqBase.terminate!(
        integrator::AbstractSundialsIntegrator,
        retcode = ReturnCode.Terminated
    )
    integrator.sol = SciMLBase.solution_new_retcode(integrator.sol, retcode)
    return integrator.opts.tstops.valtree = typeof(integrator.opts.tstops.valtree)()
end

@inline function DiffEqBase.get_du(integrator::AbstractSundialsIntegrator)
    return integrator(integrator.t, Val{1})
end

@inline function DiffEqBase.get_du!(out, integrator::AbstractSundialsIntegrator)
    return integrator(out, integrator.t, Val{1})
end

@inline function DiffEqBase.get_du(integrator::IDAIntegrator)
    return integrator.du
end

@inline function DiffEqBase.get_du!(out, integrator::IDAIntegrator)
    return out .= integrator.du
end

function DiffEqBase.change_t_via_interpolation!(
        integrator::AbstractSundialsIntegrator, t,
        modify_save_endpoint::Type{Val{T}} = Val{false},
        reinitialize_alg = nothing
    ) where {T}
    integrator.t = t
    integrator(integrator.u, integrator.t)
    return nothing
end

@inline function Base.getproperty(integrator::AbstractSundialsIntegrator, sym::Symbol)
    if sym == :dt
        return integrator.t - integrator.tprev
    elseif sym == :ps
        return ParameterIndexingProxy(integrator)
    elseif sym == :derivative_discontinuity
        return getfield(integrator, :u_modified)
    else
        return getfield(integrator, sym)
    end
end

@inline function Base.setproperty!(integrator::AbstractSundialsIntegrator, sym::Symbol, val)
    if sym == :derivative_discontinuity
        sym = :u_modified
    end
    return setfield!(integrator, sym, convert(fieldtype(typeof(integrator), sym), val))
end

function DiffEqBase.reeval_internals_due_to_modification!(
        integrator::AbstractSundialsIntegrator,
        continuous_modification = true; callback_initializealg = nothing
    )
    integrator.userfun.p = integrator.p
    return nothing
end
function DiffEqBase.reeval_internals_due_to_modification!(
        integrator::IDAIntegrator,
        continuous_modification = true; callback_initializealg = nothing
    )
    integrator.userfun.p = integrator.p
    return handle_callback_modifiers!(integrator, callback_initializealg)
end

# Required for callbacks
DiffEqBase.set_proposed_dt!(i::AbstractSundialsIntegrator, dt) = nothing

SciMLBase.has_reinit(integrator::AbstractSundialsIntegrator) = true

function restart_clock_span(integrator, tspan)
    integrator isa CVODEIntegrator || return tspan
    T = eltype(integrator.opts.tstops)
    span = T.(tspan)
    if span != tspan
        throw(ArgumentError("The CVODE schedule cannot represent the restart interval. Use a Float64 problem span."))
    end
    return span
end

function discrete_history(sol, ps, tspan)
    sys = SciMLBase.get_root_indp(sol.prob)
    return SciMLBase.create_parameter_timeseries_collection(sys, ps, tspan)
end

# Slot indices can be reused after erasing a solution. Rebuild the provider's
# history before modifying the integrator so an incompatible restart leaves
# the previous solution intact.
function fresh_discrete_solution(integrator, tspan)
    sol = integrator.sol
    hasfield(typeof(sol), :discretes) && SciMLBase.has_sys(sol.prob.f) || return sol
    ps = SII.parameter_values(integrator)
    history = discrete_history(sol, ps, tspan)
    if typeof(history) !== typeof(sol.discretes)
        throw(
            ArgumentError(
                "reinit! cannot change the type of discrete parameter storage. " *
                    "Call init with the new time span and parameters."
            )
        )
    end
    history === nothing && return sol
    @reset sol.discretes = history
    return sol
end

function rebuild_restart_heaps!(opts::DEOptions, tstops, d_discontinuities, saveat, tdir, tspan, ::Type{T}) where {T}
    opts.tstops, opts.saveat = tstop_saveat_disc_handling(
        tstops, d_discontinuities, saveat, tdir, tspan, T
    )
    return nothing
end

function DiffEqBase.reinit!(
        integrator::AbstractSundialsIntegrator,
        u0 = integrator.sol.prob.u0;
        t0 = integrator.sol.prob.tspan[1],
        tf = integrator.sol.prob.tspan[2],
        erase_sol = true,
        tstops = integrator.opts.tstops_cache,
        d_discontinuities = integrator.opts.d_discontinuities_cache,
        saveat = integrator.opts.saveat_cache,
        reinit_callbacks = true, initialize_save = true,
        reinit_retcode = true,
        reinit_cache = true
    )
    tType = typeof(integrator.t)
    tspan = (tType(t0), tType(tf))
    clock_span = restart_clock_span(integrator, tspan)
    inplace = isinplace(integrator.sol.prob)
    ida_array_restart = integrator isa IDAIntegrator && u0 isa AbstractArray
    # An out-of-place initializer can replace the native-backed state with borrowed storage.
    copy_ida_state = ida_array_restart && integrator.u === integrator.u_nvec_owner
    if ida_array_restart && inplace
        length(u0) == length(integrator.u) ||
            throw(DimensionMismatch(lazy"IDA restart state has length $(length(u0)), expected $(length(integrator.u))."))
    elseif copy_ida_state && size(u0) != size(integrator.u)
        throw(DimensionMismatch(lazy"IDA restart state has size $(size(u0)), expected $(size(integrator.u))."))
    end
    if erase_sol
        integrator.sol = fresh_discrete_solution(integrator, clock_span)
    end
    if copy_ida_state
        integrator.uprev = integrator.uprev_buffer
    end
    if copy_ida_state || inplace
        copyto!(integrator.u, u0)
        copyto!(integrator.uprev, integrator.u)
    else
        integrator.u = u0
        integrator.uprev = integrator.u
    end

    integrator.t = t0
    integrator.tprev = t0

    tdir = tspan[1] == tspan[2] ? integrator.tdir : sign(tspan[2] - tspan[1])

    rebuild_restart_heaps!(
        integrator.opts, tstops, d_discontinuities, saveat, tdir, tspan, eltype(clock_span)
    )
    integrator.tdir = tdir

    if erase_sol
        resize!(integrator.sol.u, 0)
        resize!(integrator.sol.t, 0)
        empty!(integrator.sol.interp.du)
        reset_native_steps!(integrator.sol.interp)
    end

    integrator.u_modified = false
    recovered_by_callback = false
    if integrator isa IDAIntegrator && integrator.initializealg isa BrownFullBasicInit
        tout = tspan[1] == tspan[2] ? nothing : tspan[2]
        if !initialize_brown_restart!(integrator, tout)
            retcode = integrator.sol.retcode
            integrator.sol = SciMLBase.solution_new_retcode(integrator.sol, ReturnCode.InitialFailure)
            recovered_by_callback = reinit_callbacks && initialize_callback_state!(integrator) &&
                initialize_brown_restart!(integrator, tout)
            if !recovered_by_callback
                integrator.u_modified = false
                integrator.sol = SciMLBase.solution_new_retcode(integrator.sol, ReturnCode.InitialFailure)
                return nothing
            end
            integrator.sol = SciMLBase.solution_new_retcode(integrator.sol, retcode)
        end
    else
        handle_callback_modifiers!(integrator)
    end

    if erase_sol
        if integrator.opts.save_start
            resize!(integrator.sol.u, 1)
            resize!(integrator.sol.t, 1)
            integrator.sol.t[1] = t0
            if integrator.opts.save_idxs === nothing
                # The caller can restart from integrator.u itself. Keep
                # the initial save separate from the live solver buffer.
                integrator.sol.u[1] = copy(integrator.u)
            else
                u_initial = integrator.u[integrator.opts.save_idxs]
                integrator.sol.u[1] = u_initial
            end
            if integrator isa IDAIntegrator
                save_derivative!(integrator, typeof(integrator.sol.prob.du0))
            elseif integrator.opts.dense
                # There is no current step to interpolate immediately after ReInit.
                # Evaluate the initial slope just as we do in __init.
                du = similar(integrator.u)
                integrator.f(du, integrator.u, integrator.p, t0)
                uType = typeof(integrator.sol.prob.u0)
                slopes = integrator.sol.interp.du
                save_value!(
                    slopes, du, uType <: Number ? eltype(slopes) : uType,
                    integrator.opts.save_idxs, false
                )
            end
        end
        if integrator.sol.u_analytic !== nothing
            resize!(integrator.sol.u_analytic, 0)
        end
    end

    if !erase_sol
        record_discrete_state!(integrator, nothing)
    elseif integrator.opts.save_start
        record_discrete_start!(integrator)
    end
    if recovered_by_callback
        # The first restart save already contains the callback's recovered state.
        save_callback_initialization!(integrator, !(erase_sol && integrator.opts.save_start), initialize_save)
    elseif reinit_callbacks
        initialize_callbacks!(integrator, initialize_save)
    end

    if reinit_retcode
        integrator.sol = SciMLBase.solution_new_retcode(integrator.sol, ReturnCode.Default)
    end

    return nothing
end

DiffEqBase.get_tstops(integ::AbstractSundialsIntegrator) = integ.opts.tstops
DiffEqBase.get_tstops_array(integ::AbstractSundialsIntegrator) = get_tstops(integ).valtree
function DiffEqBase.get_tstops_max(integ::AbstractSundialsIntegrator)
    return maximum(get_tstops_array(integ))
end

# SII
SII.symbolic_container(integ::AbstractSundialsIntegrator) = integ.sol
