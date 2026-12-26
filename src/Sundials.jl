# __precompile__()

module Sundials

# Load the packages whose methods invalidate other packages' compiled code first, so
# that fewer compiled callers exist to invalidate when they load.
using DataStructures: DataStructures
using CEnum: CEnum, @cenum

using DiffEqBase: DiffEqBase, get_tstops, get_tstops_array, initialize!, isinplace,
    DEVerbosity
using SciMLLogging: SciMLLogging, Standard, @SciMLMessage
using SciMLBase: SciMLBase
using SciMLOperators: AbstractSciMLOperator, update_coefficients!

# The SciML common interface that Sundials reexports (see the second `export` below), so
# that `using Sundials` on its own is enough to build a problem, solve it, drive the
# integrator from a callback, and inspect the result. The integrator functions here are
# exactly the ones Sundials implements methods for; everything stays owned and
# documented upstream.
using SciMLBase: CallbackSet, CheckInit, ContinuousCallback, DAEFunction, DAEProblem,
    DAESolution, DECallback, DEIntegrator, DEStats, DiscreteCallback, EnsembleAnalysis,
    EnsembleDistributed, EnsembleProblem, EnsembleSerial, EnsembleSolution,
    EnsembleSplitThreads, EnsembleSummary, EnsembleThreads, NoInit, NonlinearFunction,
    NonlinearProblem, NonlinearSolution, NullParameters, ODEFunction, ODEProblem,
    ODESolution, OverrideInit, ReturnCode, SplitFunction, SplitODEProblem,
    SteadyStateProblem, SteadyStateSolution, VectorContinuousCallback, add_saveat!,
    add_tstop!, addsteps!, change_t_via_interpolation!, check_error, check_error!,
    get_du, get_du!, get_tmp_cache, init, last_step_failed,
    reeval_internals_due_to_modification!, reinit!, remake, savevalues!,
    set_proposed_dt!, solve, solve!, step!, successful_retcode, terminate!, u_modified!
using DiffEqBase: BrownFullBasicInit, DefaultInit, ShampineCollocationInit
import Accessors: @reset
import ArrayInterface
import SymbolicIndexingInterface as SII
import SymbolicIndexingInterface: ParameterIndexingProxy
using Logging: Logging
using SparseArrays: SparseArrays
using LinearAlgebra: LinearAlgebra


import NonlinearSolveBase # Required for KINSOL definition to NonlinearSolve
import LinearSolve # Required for initialization

using Libdl: Libdl

const warnkeywords = (
    :isoutofdomain,
    :unstable_check,
    :calck,
    :internalnorm,
    :gamma,
    :beta1,
    :beta2,
    :qmax,
    :qmin,
    :qoldinit,
)

warnlist = Set(warnkeywords)
warnida = union(warnlist, Set((:dtmin,)))

using Sundials_jll: Sundials_jll, libsundials_core,
    libsundials_arkode, libsundials_cvodes,
    libsundials_idas, libsundials_kinsol, libsundials_nvecserial,
    libsundials_sunlinsolband, libsundials_sunlinsoldense,
    libsundials_sunlinsolklu, libsundials_sunlinsollapackband,
    libsundials_sunlinsollapackdense, libsundials_sunlinsolpcg,
    libsundials_sunlinsolspbcgs, libsundials_sunlinsolspfgmr,
    libsundials_sunlinsolspgmr, libsundials_sunlinsolsptfqmr,
    libsundials_sunmatrixband, libsundials_sunmatrixdense,
    libsundials_sunmatrixsparse, libsundials_sunnonlinsolfixedpoint,
    libsundials_sunnonlinsolnewton

export SundialsODEAlgorithm, SundialsDAEAlgorithm, ARKODE, CVODE_BDF, CVODE_Adams, IDA,
    KINSOL

# Reexported SciML common interface; approved via `reexports_allow` in test/qa/qa.jl.
export CallbackSet, CheckInit, ContinuousCallback, DAEFunction, DAEProblem,
    DAESolution, DECallback, DEIntegrator, DEStats, DiscreteCallback, EnsembleAnalysis,
    EnsembleDistributed, EnsembleProblem, EnsembleSerial, EnsembleSolution,
    EnsembleSplitThreads, EnsembleSummary, EnsembleThreads, NoInit, NonlinearFunction,
    NonlinearProblem, NonlinearSolution, NullParameters, ODEFunction, ODEProblem,
    ODESolution, OverrideInit, ReturnCode, SplitFunction, SplitODEProblem,
    SteadyStateProblem, SteadyStateSolution, VectorContinuousCallback, add_saveat!,
    add_tstop!, addsteps!, change_t_via_interpolation!, check_error, check_error!,
    get_du, get_du!, get_tmp_cache, init, last_step_failed,
    reeval_internals_due_to_modification!, reinit!, remake, savevalues!,
    set_proposed_dt!, solve, solve!, step!, successful_retcode, terminate!, u_modified!
export BrownFullBasicInit, DefaultInit, ShampineCollocationInit

@static if VERSION >= v"1.11.0-DEV.469"
    eval(Expr(:public, :save_discrete_start!, :save_discrete_state!, :cvode_native_clock))
end

# some definitions from the system C headers wrapped into the types_and_consts.jl
const DBL_MAX = prevfloat(Inf)
const DBL_MIN = nextfloat(-Inf)
const DBL_EPSILON = eps(Cdouble)
const int64_t = Int64
const MPI_DOUBLE = nothing
const MPI_INT64_T = nothing
macro SUNDIALS_F77_FUNC(name, NAME)
    return Symbol(string(name) * "_64_")
end

const SPARSE_SOLVERS = (:KLU,)

include("../lib/libsundials_common.jl")
include("types_and_consts_additions.jl")

include("handle.jl")
include("nvector_wrapper.jl")

include("../lib/libsundials_api.jl")

# `sunindextype` is Int64 in the Clang wrappers, while Julia `length`/`Int` are
# Int32 on 32-bit hosts. Convert at the API boundary so call sites can pass
# native sizes.
SUNDenseMatrix(M::Integer, N::Integer, sunctx::SUNContext) =
    SUNDenseMatrix(sunindextype(M), sunindextype(N), sunctx)
SUNBandMatrix(N::Integer, mu::Integer, ml::Integer, sunctx::SUNContext) =
    SUNBandMatrix(sunindextype(N), sunindextype(mu), sunindextype(ml), sunctx)
function SUNSparseMatrix(M::Integer, N::Integer, NNZ::Integer, sparsetype, ctx::SUNContext)
    return SUNSparseMatrix(
        sunindextype(M), sunindextype(N), sunindextype(NNZ),
        convert(Cint, sparsetype), ctx
    )
end
N_VMake_Serial(vec_length::Integer, v_data, sunctx::SUNContext) =
    N_VMake_Serial(sunindextype(vec_length), v_data, sunctx)

for ff in names(@__MODULE__; all = true)
    fname = string(ff)
    if occursin("SetLinearSolver", fname) &&
            !occursin("#", fname) && # filter out compiler generated names
            !occursin("Dls", fname) && !occursin("Spils", fname) # filter out old names
        @eval function $ff(mem, LS::SUNLinearSolver, A::Ptr, args...)
            return $ff(
                mem, LS,
                convert(SUNMatrix, A),
                args...
            )
        end
    end
end

include("simple.jl")
include("common_interface/function_types.jl")
include("common_interface/verbosity.jl")
include("common_interface/algorithms.jl")
include("common_interface/integrator_types.jl")
include("common_interface/integrator_utils.jl")
include("common_interface/initialize.jl")
include("common_interface/solve.jl")

import PrecompileTools

PrecompileTools.@compile_workload begin
    function lorenz(du, u, p, t)
        du[1] = 10.0(u[2] - u[1])
        du[2] = u[1] * (28.0 - u[3]) - u[2]
        du[3] = u[1] * u[2] - (8 / 3) * u[3]
    end

    function lorenz_oop(u, p, t)
        [10.0(u[2] - u[1]), u[1] * (28.0 - u[3]) - u[2], u[1] * u[2] - (8 / 3) * u[3]]
    end

    solver_list = [
        ARKODE(), CVODE_Adams(), CVODE_BDF(),
    ]

    prob_list = [
        ODEProblem(lorenz, [1.0; 0.0; 0.0], (0.0, 1.0)),
        ODEProblem(lorenz, [1.0; 0.0; 0.0], (0.0, 1.0), Float64[]),
    ]

    for prob in prob_list, solver in solver_list

        solve(prob, solver)(0.5)
    end

    prob_list = nothing

    function f(out, du, u, p, t)
        out[1] = -0.04u[1] + 1.0e4 * u[2] * u[3] - du[1]
        out[2] = +0.04u[1] - 3.0e7 * u[2]^2 - 1.0e4 * u[2] * u[3] - du[2]
        out[3] = u[1] + u[2] + u[3] - 1.0
    end
    u₀ = [1.0, 0, 0]
    du₀ = [-0.04, 0.04, 0.0]
    tspan = (0.0, 100000.0)
    differential_vars = [true, true, false]
    for p in (NullParameters(), Float64[])
        prob = DAEProblem(f, du₀, u₀, tspan, p, differential_vars = differential_vars)
        solve(prob, IDA())
    end

    prob = nothing
end

##################################################################
# Deprecations
##################################################################

end # module
