using Sundials, Test
import SciMLBase

# `du = -u + p` with `u(0) = 0` and `p = 2` has `u(t) = 2 * (1 - exp(-t))`.
# Dropping the rate to `p = 0` at `t = 4` then gives
# `u(8) = 2 * (1 - exp(-4)) * exp(-4)`, and a bolus of `10` at `t = 4`
# gives `u(8) = 2 + (2 * (1 - exp(-4)) + 10 - 2) * exp(-4)`.
function discontinuity_f!(du, u, p, t)
    du[1] = -u[1] + p[1]
    return nothing
end

const EXACT_RATE = 2 * (1 - exp(-4)) * exp(-4)
const EXACT_BOLUS = 2 + (2 * (1 - exp(-4)) + 10 - 2) * exp(-4)

function discontinuity_ode_case(alg, mode; advance_to_tstop = false, use_step = false)
    integrator = init(
        ODEProblem(discontinuity_f!, [0.0], (0.0, 8.0), [2.0]), alg;
        abstol = 1.0e-10, reltol = 1.0e-10, tstops = [4.0], advance_to_tstop
    )
    while integrator.t < 4.0
        step!(integrator)
    end
    exact = if mode == :bolus
        integrator.u[1] += 10
        EXACT_BOLUS
    elseif mode == :rate_newp
        integrator.p = [0.0]
        EXACT_RATE
    else
        integrator.p[1] = 0.0
        EXACT_RATE
    end
    SciMLBase.derivative_discontinuity!(integrator, true)
    if use_step
        while integrator.t < 8.0
            step!(integrator)
        end
    else
        solve!(integrator)
    end
    return integrator, exact
end

for alg in (CVODE_BDF(), CVODE_Adams(), ARKODE(), ARKODE(Sundials.Explicit()))
    for mode in (:rate, :bolus)
        integrator, exact = discontinuity_ode_case(alg, mode)
        @test integrator.sol.retcode == ReturnCode.Success
        @test integrator.u[1] ≈ exact atol = 1.0e-6 rtol = 1.0e-6
    end
end

# `step!` as the first call after the change, in both `step!` branches.
integrator, exact = discontinuity_ode_case(CVODE_BDF(), :bolus; use_step = true)
@test integrator.u[1] ≈ exact atol = 1.0e-6 rtol = 1.0e-6
integrator, exact = discontinuity_ode_case(
    CVODE_BDF(), :bolus; advance_to_tstop = true, use_step = true
)
@test integrator.u[1] ≈ exact atol = 1.0e-6 rtol = 1.0e-6

# Replacing the parameter object instead of mutating it in place.
integrator, exact = discontinuity_ode_case(CVODE_BDF(), :rate_newp)
@test integrator.u[1] ≈ exact atol = 1.0e-6 rtol = 1.0e-6

function discontinuity_dae_f!(out, du, u, p, t)
    out[1] = du[1] + u[1] - p[1]
    return nothing
end

# IDA with a consistent `du` supplied alongside the bolus.
integrator = init(
    DAEProblem(
        discontinuity_dae_f!, [2.0], [0.0], (0.0, 8.0), [2.0];
        differential_vars = [true]
    ),
    IDA(); abstol = 1.0e-10, reltol = 1.0e-10, tstops = [4.0]
)
while integrator.t < 4.0
    step!(integrator)
end
integrator.u[1] += 10
integrator.du[1] = -integrator.u[1] + integrator.p[1]
SciMLBase.derivative_discontinuity!(integrator, true)
solve!(integrator)
@test integrator.sol.retcode == ReturnCode.Success
@test integrator.u[1] ≈ EXACT_BOLUS atol = 1.0e-6 rtol = 1.0e-6

# IDA with `du` left inconsistent; Brown initialization recomputes it.
integrator = init(
    DAEProblem(
        discontinuity_dae_f!, [2.0], [0.0], (0.0, 8.0), [2.0];
        differential_vars = [true]
    ),
    IDA(); abstol = 1.0e-10, reltol = 1.0e-10, tstops = [4.0],
    initializealg = Sundials.BrownFullBasicInit()
)
while integrator.t < 4.0
    step!(integrator)
end
integrator.u[1] += 10
SciMLBase.derivative_discontinuity!(integrator, true)
solve!(integrator)
@test integrator.sol.retcode == ReturnCode.Success
@test integrator.u[1] ≈ EXACT_BOLUS atol = 1.0e-6 rtol = 1.0e-6
