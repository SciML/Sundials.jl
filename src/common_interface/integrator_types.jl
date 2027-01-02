mutable struct DEOptions{
        SType, TstopType, TstopType2, DType, SIX, CType, reltolType,
        abstolType,
        F5,
    }
    saveat::SType
    tstops::TstopType
    saveat_cache::Any
    tstops_cache::TstopType2
    d_discontinuities_cache::DType
    save_start::Bool
    save_everystep::Bool
    save_idxs::SIX
    dense::Bool
    timeseries_errors::Bool
    dense_errors::Bool
    save_on::Bool
    save_end::Bool
    finalizing::Bool
    callback::CType
    abstol::abstolType
    reltol::reltolType
    verbose::DEVerbosity
    advance_to_tstop::Bool
    stop_at_next_tstop::Bool
    progress::Bool
    progress_steps::Int
    progress_name::String
    progress_message::F5
    progress_id::Symbol
    maxiters::Int
end

abstract type AbstractSundialsIntegrator{algType} <:
SciMLBase.AbstractODEIntegrator{algType, true, Vector{Float64}, Float64} end

@inline function with_interpolation_nvector(f, out::DenseVector{realtype}, ctx::ContextHandle)
    cc = Base.cconvert(Ptr{realtype}, out)
    return GC.@preserve out cc ctx begin
        nv = N_VMake_Serial(length(out), Base.unsafe_convert(Ptr{realtype}, cc), ctx.ctx)
        nv == C_NULL && throw(OutOfMemoryError())
        try
            f(nv)
        finally
            N_VDestroy_Serial(nv)
        end
    end
end

mutable struct CVODEIntegrator{
        uType,
        pType,
        solType,
        algType,
        fType,
        UFType,
        JType,
        oType,
        LStype,
        Atype,
        CallbackCacheType,
        IA,
    } <: AbstractSundialsIntegrator{algType}
    u::uType
    u_nvec::NVector
    p::pType
    t::Float64
    tprev::Float64
    mem::Handle{CVODEMem}
    LS::LStype
    A::Atype
    NLS::NonLinSolHandle
    sol::solType
    alg::algType
    f::fType
    userfun::UFType
    jac::JType
    opts::oType
    tout::Vector{Float64}
    tdir::Float64
    initial_step::Float64
    minimum_step::Float64
    u_modified::Bool
    tmp::uType
    uprev::uType
    flag::Cint
    just_hit_tstop::Bool
    event_last_time::Int
    vector_event_last_time::Int
    callback_cache::CallbackCacheType
    last_event_error::Float64
    initializealg::IA
    ctx_handle::ContextHandle
end

function (integrator::CVODEIntegrator)(
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing
    ) where {T}
    if SciMLBase.has_symbolic_idxs(idxs)
        return SciMLBase.symbolic_interpolation(integrator, t, idxs, deriv)
    end
    out = similar(integrator.u)
    integrator.flag = with_interpolation_nvector(vec(out), integrator.ctx_handle) do nv
        @checkflag CVodeGetDky(integrator.mem, t, Cint(T), nv) false integrator.opts.verbose
    end
    return idxs === nothing ? out : out[idxs]
end

function (integrator::CVODEIntegrator)(
        out,
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing
    ) where {T}
    integrator.flag = with_interpolation_nvector(vec(out), integrator.ctx_handle) do nv
        @checkflag CVodeGetDky(integrator.mem, t, Cint(T), nv) false integrator.opts.verbose
    end
    return idxs === nothing ? out : @view out[idxs]
end

mutable struct ARKODEIntegrator{
        uType,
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
        MemType,
        IA,
    } <: AbstractSundialsIntegrator{ARKODE}
    u::uType
    u_nvec::NVector
    p::pType
    t::Float64
    tprev::Float64
    mem::Handle{MemType}
    LS::LStype
    A::Atype
    MLS::MLStype
    M::Mtype
    NLS::NonLinSolHandle
    sol::solType
    alg::algType
    f::fType
    userfun::UFType
    jac::JType
    opts::oType
    tout::Vector{Float64}
    tdir::Float64
    u_modified::Bool
    tmp::uType
    uprev::uType
    flag::Cint
    just_hit_tstop::Bool
    event_last_time::Int
    vector_event_last_time::Int
    callback_cache::CallbackCacheType
    last_event_error::Float64
    initializealg::IA
    cfj1::Ptr{Cvoid} # implicit RHS for ARKStep, RHS for ERKStep
    cfj2::Ptr{Cvoid} # explicit RHS for ARKStep (C_NULL if none)
    ctx_handle::ContextHandle
end

# runic: off
# Runic reformats callable struct syntax in a way that is incompatible with Julia < 1.13
function (integrator::ARKODEIntegrator{
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType, ARKStepMem, IA,
    })(
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing,
    ) where {
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType, IA, T,
    }
    if SciMLBase.has_symbolic_idxs(idxs)
        return SciMLBase.symbolic_interpolation(integrator, t, idxs, deriv)
    end
    out = similar(integrator.u)
    integrator.flag = with_interpolation_nvector(vec(out), integrator.ctx_handle) do nv
        @checkflag ARKStepGetDky(integrator.mem, t, Cint(T), nv) false integrator.opts.verbose
    end
    return idxs === nothing ? out : out[idxs]
end

function (integrator::ARKODEIntegrator{
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType, ERKStepMem, IA,
    })(
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing,
    ) where {
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType, IA, T,
    }
    if SciMLBase.has_symbolic_idxs(idxs)
        return SciMLBase.symbolic_interpolation(integrator, t, idxs, deriv)
    end
    out = similar(integrator.u)
    integrator.flag = with_interpolation_nvector(vec(out), integrator.ctx_handle) do nv
        @checkflag ERKStepGetDky(integrator.mem, t, Cint(T), nv) false integrator.opts.verbose
    end
    return idxs === nothing ? out : out[idxs]
end

function (integrator::ARKODEIntegrator{
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType, ARKStepMem, IA,
    })(
        out,
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing,
    ) where {
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType, IA, T,
    }
    integrator.flag = with_interpolation_nvector(vec(out), integrator.ctx_handle) do nv
        @checkflag ARKStepGetDky(integrator.mem, t, Cint(T), nv) false integrator.opts.verbose
    end
    return idxs === nothing ? out : @view out[idxs]
end

function (integrator::ARKODEIntegrator{
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType, ERKStepMem, IA,
    })(
        out,
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing,
    ) where {
        N, pType, solType, algType, fType, UFType, JType, oType,
        LStype, Atype, MLStype, Mtype, CallbackCacheType, IA, T,
    }
    integrator.flag = with_interpolation_nvector(vec(out), integrator.ctx_handle) do nv
        @checkflag ERKStepGetDky(integrator.mem, t, Cint(T), nv) false integrator.opts.verbose
    end
    return idxs === nothing ? out : @view out[idxs]
end
# runic: on

mutable struct IDAIntegrator{
        uType,
        duType,
        pType,
        solType,
        algType,
        fType,
        UFType,
        JType,
        oType,
        LStype,
        Atype,
        CallbackCacheType,
        IA,
    } <: AbstractSundialsIntegrator{IDA}
    u::uType
    du::duType
    p::pType
    t::Float64
    tprev::Float64
    mem::Handle{IDAMem}
    LS::LStype
    A::Atype
    sol::solType
    alg::algType
    f::fType
    userfun::UFType
    jac::JType
    opts::oType
    tout::Vector{Float64}
    tdir::Float64
    u_modified::Bool
    tmp::uType
    uprev::uType
    uprev_buffer::uType
    flag::Cint
    iter::Int
    just_hit_tstop::Bool
    event_last_time::Int
    vector_event_last_time::Int
    callback_cache::CallbackCacheType
    last_event_error::Float64
    u_nvec::NVector
    u_nvec_owner::uType
    du_nvec::NVector
    diff_vars_nvec::Union{NVector, Nothing}  # Preallocated NVector for differential_vars
    initializealg::IA
    callbacks_pending_finalization::Bool
    ctx_handle::ContextHandle
end

function (integrator::IDAIntegrator)(
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing
    ) where {T}
    if SciMLBase.has_symbolic_idxs(idxs)
        return SciMLBase.symbolic_interpolation(integrator, t, idxs, deriv)
    end
    out = similar(integrator.u)
    interpolate_ida!(out, integrator, t, T)
    return idxs === nothing ? out : out[idxs]
end

function (integrator::IDAIntegrator)(
        out,
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing
    ) where {T}
    interpolate_ida!(out, integrator, t, T)
    return idxs === nothing ? out : @view out[idxs]
end

function interpolate_ida!(out, integrator::IDAIntegrator, t, order)
    flag = with_interpolation_nvector(vec(out), integrator.ctx_handle) do nv
        @checkflag IDAGetDky(integrator.mem, t, Cint(order), nv) false integrator.opts.verbose
    end
    # A live read cannot clear a failed Brown initialization.
    failed_brown_initialization(integrator) || (integrator.flag = flag)
    return nothing
end
function (integrator::IDAIntegrator)(
        out::SubArray,
        t::Number,
        deriv::Type{Val{T}} = Val{0};
        idxs = nothing
    ) where {T}
    throw(ArgumentError("Views are not supported with IDA!"))
end

###  Error check (retcode)

function DiffEqBase.check_error(integrator::AbstractSundialsIntegrator)
    failed_brown_initialization(integrator) && return ReturnCode.InitialFailure
    return interpret_sundials_retcode(integrator.flag)
end

failed_brown_initialization(::AbstractSundialsIntegrator) = false
function failed_brown_initialization(integrator::IDAIntegrator)
    return integrator.initializealg isa BrownFullBasicInit &&
        integrator.flag < 0 && integrator.sol.retcode == ReturnCode.InitialFailure
end

SciMLBase.postamble!(integrator::AbstractSundialsIntegrator) = nothing
# No-op postamble! to make DiffEqBase.check_error! (and hence iterator interface
# implemented in DiffEqBase) work.

### Iterator interface

# IDA and CVODE store signed stop priorities. CVODE can reach a stop one ulp away.
next_stop_time(i::AbstractSundialsIntegrator) = first(i.opts.tstops)
next_stop_time(i::Union{CVODEIntegrator, IDAIntegrator}) = i.tdir * first(i.opts.tstops)
before_next_stop(i::AbstractSundialsIntegrator) = i.tdir * (i.t - next_stop_time(i)) < -1.0e6eps()
before_next_stop(i::CVODEIntegrator) = i.tdir * i.t < first(i.opts.tstops)

@inline function DiffEqBase.step!(integrator::AbstractSundialsIntegrator)
    handle_pending_modifications!(integrator) || return nothing
    if integrator.opts.advance_to_tstop
        # The call to first is an overload of Base.first implemented in DataStructures
        while !isempty(integrator.opts.tstops) && before_next_stop(integrator)
            tstop = next_stop_time(integrator)
            set_stop_time(integrator, tstop)
            integrator.tprev = integrator.t
            if !(integrator.opts.callback.continuous_callbacks isa Tuple{})
                integrator.uprev .= integrator.u
            end
            solver_step(integrator, tstop)
            integrator.t = first(integrator.tout)
            SciMLBase.check_error!(integrator) != ReturnCode.Success && return
            handle_callbacks!(integrator)
            SciMLBase.check_error!(integrator) != ReturnCode.Success && return
        end
    else
        integrator.tprev = integrator.t
        if !(integrator.opts.callback.continuous_callbacks isa Tuple{})
            integrator.uprev .= integrator.u
        end
        if !isempty(integrator.opts.tstops)
            tstop = next_stop_time(integrator)
            set_stop_time(integrator, tstop)
            solver_step(integrator, tstop)
        else
            solver_step(integrator, 1.0) # fake tstop
        end
        integrator.t = first(integrator.tout)
        SciMLBase.check_error!(integrator) != ReturnCode.Success && return
        handle_callbacks!(integrator)
        SciMLBase.check_error!(integrator) != ReturnCode.Success && return
    end
    handle_tstop!(integrator)
    return nothing
end
