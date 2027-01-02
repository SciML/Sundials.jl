using Sundials, Test
using SciMLBase: NoInit, check_error!, derivative_discontinuity!, get_du
using DAEProblemLibrary: prob_dae_resrob
using DiffEqCallbacks
using DiffEqBase
using FixedSizeArrays: FixedSizeVector

# Test DAE
mutable struct precflags
    prec_used::Bool
    psetup_used::Bool
end

p = precflags(false, false)
prob = DAEProblem(
    prob_dae_resrob.f, prob_dae_resrob.du0, prob_dae_resrob.u0,
    prob_dae_resrob.tspan, p
)

dt = 1000
saveat = float(collect(0:dt:100000))
sol1 = solve(prob, IDA())
@info "Multiple abstol"
sol = solve(prob, IDA(); abstol = [1.0e-9, 1.0e-8, 1.0e-7])
@info "Band solver"
sol2 = solve(prob, IDA(; linear_solver = :Band, jac_upper = 2, jac_lower = 2))
# Testing iterative solvers
@info "GMRES solver"
sol3 = solve(prob, IDA(; linear_solver = :GMRES))
@info "TFQMR solver"
sol5 = solve(prob, IDA(; linear_solver = :TFQMR))  # Returns ConvergenceFailure
@info "FGMRES solver"
sol6 = solve(prob, IDA(; linear_solver = :FGMRES))
@info "PCG solver"
sol7 = solve(prob, IDA(; linear_solver = :PCG))  # Returns MaxIters
#sol4 = solve(prob,IDA(linear_solver=:BCG)) # Fails but doesn't throw an error?
# @info "KLU solver"
# sol8 = solve(prob, IDA(; linear_solver = :KLU)) # Requires sparse Jacobian prototype

# Testing LapackBand/LapackDense solvers
sol9 = solve(prob, IDA(; linear_solver = :LapackBand, jac_upper = 2, jac_lower = 2))
sol10 = solve(prob, IDA(; linear_solver = :LapackDense))
sol11 = solve(prob, IDA(; linear_solver = :Dense))

# Test that LAPACK solvers work
@test sol9.retcode == ReturnCode.Success
@test sol10.retcode == ReturnCode.Success
@test sol11.retcode == ReturnCode.Success
@test isapprox(sol1.u[end], sol9.u[end]; rtol = 1.0e-3)
@test isapprox(sol1.u[end], sol10.u[end]; rtol = 1.0e-3)
@test isapprox(sol1.u[end], sol11.u[end]; rtol = 1.0e-3)

# Test iterative solvers work
@test sol3.retcode == ReturnCode.Success
@test_broken sol5.retcode == ReturnCode.Success  # TFQMR has convergence issues
@test sol6.retcode == ReturnCode.Success
@test_broken sol7.retcode == ReturnCode.Success  # PCG requires symmetric linear system
# Iterative solvers without preconditioner are unstable - mark as broken
@test_broken isapprox(sol1.u[end], sol3.u[end]; rtol = 1.0e-3)  # GMRES without preconditioner
@test_broken isapprox(sol1.u[end], sol5.u[end]; rtol = 1.0e-3)  # TFQMR convergence issues
@test_broken isapprox(sol1.u[end], sol6.u[end]; rtol = 1.0e-3)  # FGMRES without preconditioner
@test_broken isapprox(sol1.u[end], sol7.u[end]; rtol = 1.0e-3)  # PCG requires symmetric

# Test identity preconditioner
prec = (z, r, p, t, y, fy, resid, gamma, delta) -> (p.prec_used = true; z .= r)
psetup = (p, t, resid, u, du, gamma) -> (p.psetup_used = true)
@info "GMRES for identity preconditioner"
sol4 = solve(prob, IDA(; linear_solver = :GMRES, prec = prec))
@test p.prec_used
@info "GMRES with pset"
sol4 = solve(prob, IDA(; linear_solver = :GMRES, prec = prec, psetup = psetup))
@test p.psetup_used

@info "IDA with save_start=false"
@test SciMLBase.successful_retcode(solve(prob, IDA(); save_start = false))

@info "IDA with saveat"
sol = solve(prob, IDA(); saveat = saveat)

@test sol.t == saveat
@info "IDA with saveat everystep"
sol = solve(prob, IDA(); saveat = saveat, save_everystep = true)

@test sol.t != saveat
@test intersect(sol.t, saveat) == saveat
@info "IDA with tstops"
for tstops in (0.9, [0.9], (0.9,))
    local sol = solve(prob, IDA(); tstops)
    @test 0.9 ∈ sol.t
end

for d_discontinuities in (0.9, [0.9], (0.9,))
    local sol = solve(prob, IDA(); d_discontinuities)
    @test 0.9 ∈ sol.t
end

@test solve(prob, IDA(); save_idxs = 1).u isa Vector{Float64}

# The endpoint save applies save_idxs and records the matching derivative.
function endpoint_rate_dae!(res, du, u, p, t)
    res[1] = du[1] - 2.0
    res[2] = du[2] + 1.0
    return
end
endpoint_dae = DAEProblem(
    endpoint_rate_dae!, [2.0, -1.0], [1.0, 3.0], (0.0, 1.0);
    differential_vars = [true, true]
)
sol = solve(
    endpoint_dae, IDA(); save_idxs = 2, save_everystep = false, dense = true
)
@test SciMLBase.successful_retcode(sol)
@test sol.t == [0.0, 1.0]
@test sol.u ≈ [3.0, 2.0]
@test sol.interp.du ≈ [-1.0, -1.0]

prob = deepcopy(prob_dae_resrob)
prob2 = DAEProblem(prob.f, prob.du0, prob.u0, (1.0, 0.0))
sol = solve(prob2, IDA())
@test maximum(diff(sol.t)) < 0 # Make sure all go negative

function f!(res, du, u, p, t)
    res[1] = du[1] - 1.01
    return
end

u0 = [0.0]
du0 = [1.01] #consistent
tspan = (0.0, 10.0)

dae_prob = DAEProblem(f!, du0, u0, tspan; differential_vars = [true])
sol = solve(dae_prob, IDA())
@test sol.retcode == ReturnCode.Success

du0 = [0.0] # inconsistent
dae_prob = DAEProblem(f!, du0, u0, tspan; differential_vars = [true])
sol = solve(dae_prob, IDA(); initializealg = BrownFullBasicInit())

function f!(res, du, u, p, t)
    res[1] = u[1] - 1.01
    return
end

u0 = [0.0] #inconsistent
du0 = [0.0]
tspan = (0.0, 10.0)

dae_prob = DAEProblem(f!, du0, u0, tspan; differential_vars = [false])
#Currently broken because initialize_dae! in OrdiniaryDiffEq specializes on ODEIntegrator
init(dae_prob, IDA(), initializealg = NoInit()).u == [0.0]

# test that initializers which modify states actually modify the states
struct DumbInit <: DiffEqBase.DAEInitializationAlgorithm end
function DiffEqBase.initialize_dae!(
        integrator::Sundials.IDAIntegrator,
        initializealg::DumbInit
    )
    integrator.u .= 1
    integrator.u_modified = true
    return DiffEqBase.initialize_dae!(integrator, Sundials.BrownFullBasicInit())
end
f(du, u, p, t) = du - u # u(t) = exp(t)
prob = DAEProblem(f, zeros(1), zeros(1), (0, 1), differential_vars = trues(1))
sol = solve(prob, IDA(), initializealg = DumbInit())
# test that initializealg is reflected in the sol
isapprox(only(sol.u[begin]), 1, rtol = 1.0e-3)
# test that solve produced the right answer.
isapprox(only(sol.u[end]), exp(1), rtol = 1.0e-3)

f_noconverge(out, du, u, p, t) = out .= [du[1] + u[1] / (t - 1)]
prob = DAEProblem(f_noconverge, [1.0], [1.0], (0, 2); differential_vars = [true])
sol = solve(prob, IDA())
@test !(sol.retcode in (ReturnCode.Success,))

# Test that we're saving the correct initial data for du
function f_initial_data(du, u, p, t)
    return [du[1] - (u[1] + 10.0)]
end
prob = DAEProblem(f_initial_data, [0.0], [1.0], (0.0, 1.0); differential_vars = [true])
sol = solve(prob, IDA(), initializealg = Sundials.BrownFullBasicInit())
# If this is one, it incorrectly saved u, if it is 0., it incorrectly solved
# the pre-init value rather than the post-init one.
@test sol(0.0, Val{1})[1] ≈ 11.0

# test that callbacks modifying p get the new p
daefun = (du, u, p, t) -> [du[1] - u[2], u[2] - p]
callback = PresetTimeCallback(0.5, integ -> (integ.p = -integ.p;))
prob = DAEProblem(
    daefun, [0.0, 0.0], [0.0, -1.0], (0.0, 1), 1;
    differential_vars = [true, false], callback
)
sol = solve(prob, IDA(), initializealg = Sundials.BrownFullBasicInit())
@test sol.retcode == ReturnCode.Success
# test that the callback flipping p caused u[2] to get flipped.
first_t = findfirst(isequal(0.5), sol.t)
@test sol.u[first_t][2] ≈ -sol.u[first_t + 1][2]

@testset "In-place IDA restart from a matrix or flat checkpoint" begin
    start = [1.0 4.0; 3.0 7.0]
    rate = [2.0 -1.0; 0.0 0.0]
    function residual!(r, du, u, p, t)
        r[1, 1] = du[1, 1] - 2
        r[2, 1] = u[2, 1] - 3
        r[1, 2] = du[1, 2] + 1
        r[2, 2] = u[2, 2] - 7
        return nothing
    end
    prob = DAEProblem(
        residual!, copy(rate), start + 2rate, (0.0, 1.0);
        differential_vars = Bool[1 1; 0 0]
    )

    @testset "checkpoint size = $(size(checkpoint))" for checkpoint in (copy(start), vec(copy(start)))
        integ = init(
            prob, IDA(); dense = false, saveat = [0.5, 1.0], abstol = 1.0e-10, reltol = 1.0e-8
        )
        initial = copy(integ.u)
        @test_throws DimensionMismatch reinit!(integ, [8.0, 9.0, 10.0]; t0 = 0.25)
        @test integ.t == only(integ.sol.t) == 0.0
        @test integ.u == only(integ.sol.u) == initial

        original_checkpoint = copy(checkpoint)
        reinit!(integ, checkpoint)
        @test size(integ.u) == size(integ.uprev) == size(start)
        @test integ.u == integ.uprev == only(integ.sol.u) == start
        SciMLBase.derivative_discontinuity!(integ, true)
        step!(integ, 0.5, true)
        @test integ.t == 0.5
        @test isapprox(integ.u, start + 0.5rate; atol = 1.0e-8, rtol = 0)
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test sol.t == [0.0, 0.5, 1.0]
        @test all(size(u) == size(start) && isapprox(u, start + t * rate; atol = 1.0e-8, rtol = 0) for (u, t) in zip(sol.u, sol.t))
        @test isapprox(integ.u, start + rate; atol = 1.0e-8, rtol = 0)
        @test checkpoint == original_checkpoint
    end

    oop = DAEProblem((du, u, p, t) -> du - rate, copy(rate), copy(start), prob.tspan)
    integ = init(oop, IDA(); dense = false)
    @test_throws DimensionMismatch reinit!(integ, vec(start .+ 1))
    @test integ.u == only(integ.sol.u) == start
end

@testset "Out-of-place IDA restart keeps the live state" begin
    residual(du, u, p, t) = [du[1] + u[1], u[2] - u[1]^2]
    exact(t) = [exp(-t), exp(-2t)]

    @testset "$state, $initializealg" for state in (Vector, FixedSizeVector),
            (initializealg, z_guess) in ((DefaultInit(), 1.0), (BrownFullBasicInit(), 2.0))
        prob = DAEProblem(
            residual, state([-1.0, -2.0]), state(exact(0.0)), (0.0, 1.0);
            differential_vars = [true, false]
        )
        integ = init(
            prob, IDA(); initializealg, dense = false, saveat = [0.5, 1.0],
            abstol = 1.0e-10, reltol = 1.0e-8
        )
        owned = integ.u
        previous = integ.uprev
        guess = state([1.0, z_guess])
        replacement = copy(guess)
        for u0 in (guess, owned, replacement)
            reinit!(integ, u0)
            @test integ.u === owned
            @test integ.uprev === previous
            @test integ.uprev == u0
            @test isapprox(integ.u, exact(0.0); atol = 1.0e-6, rtol = 0)
            @test only(integ.sol.t) == 0.0
            @test isapprox(only(integ.sol.u), exact(0.0); atol = 1.0e-6, rtol = 0)
        end

        @test_throws DimensionMismatch reinit!(integ, state([2.0]))
        @test isapprox(integ.u, exact(0.0); atol = 1.0e-6, rtol = 0)
        @test only(integ.sol.t) == 0.0
        @test isapprox(only(integ.sol.u), exact(0.0); atol = 1.0e-6, rtol = 0)

        step!(integ, 0.5, true)
        @test integ.t == 0.5
        @test isapprox(integ.u, exact(0.5); atol = 1.0e-6, rtol = 0)
        sol = solve!(integ)
        @test successful_retcode(sol)
        @test sol.t == [0.0, 0.5, 1.0]
        @test all(isapprox(u, exact(t); atol = 1.0e-6, rtol = 0) for (u, t) in zip(sol.u, sol.t))
        @test isapprox(integ.u, exact(1.0); atol = 1.0e-6, rtol = 0)
        @test guess == replacement == [1.0, z_guess]
    end
end

@testset "Consistent IDA restart save" begin
    function restart_residual!(res, du, u, p, t)
        res[1] = du[1] + u[1]
        res[2] = u[2] - u[1]
        return nothing
    end
    prob = DAEProblem(
        restart_residual!, [-1.0, 0.0], [1.0, 1.0], (0.0, 0.5);
        differential_vars = [true, false]
    )

    @testset "save_idxs = $save_idxs" for save_idxs in (nothing, [2], 2)
        integ = init(prob, IDA(); initializealg = BrownFullBasicInit(), save_start = true, save_idxs)
        expected = save_idxs === nothing ? [1.0, 1.0] : [1.0, 1.0][save_idxs]

        reinit!(integ, [1.0, 2.0]; t0 = 0.125, reinit_callbacks = false)
        @test integ.u ≈ [1.0, 1.0]
        @test only(integ.sol.t) == 0.125
        @test only(integ.sol.u) ≈ expected

        saved = deepcopy(integ.sol.u)
        reinit!(integ, [1.0, 3.0]; t0 = 0.25, erase_sol = false, reinit_callbacks = false)
        @test integ.u ≈ [1.0, 1.0]
        @test only(integ.sol.t) == 0.125
        @test integ.sol.u == saved
    end
end

@testset "Out-of-place OverrideInit preserves the checkpoint" begin
    residual(du, u, p, t) = [du[1] - 2.0, u[2] - 3.0]
    initprob = SciMLBase.NonlinearProblem((u, p) -> u .- 1.0, [0.5, 0.5])
    @testset "borrowed = $borrowed" for borrowed in (true, false)
        checkpoint = [1.0, 3.0]
        initdata = SciMLBase.OverrideInitData(
            initprob, nothing, _ -> (borrowed ? checkpoint : copy(checkpoint)), nothing
        )
        f = SciMLBase.DAEFunction{false}(residual; initialization_data = initdata)
        prob = DAEProblem(
            f, [2.0, 0.0], [1.0, 3.0], (0.0, 1.0); differential_vars = [true, false]
        )
        integ = init(
            prob, IDA(); dense = false, saveat = [0.5, 1.0], abstol = 1.0e-10, reltol = 1.0e-8
        )
        reinit!(integ, [5.0, 3.0]; reinit_callbacks = false)
        @test checkpoint == [1.0, 3.0]
        @test integ.u == [1.0, 3.0]
        @test only(integ.sol.t) == 0.0
        @test only(integ.sol.u) == [1.0, 3.0]

        sol = solve!(integ)
        @test sol.retcode == ReturnCode.Success
        @test sol.t == [0.0, 0.5, 1.0]
        @test all(isapprox(u, [1 + 2t, 3.0]; atol = 1.0e-6, rtol = 0) for (u, t) in zip(sol.u, sol.t))
        @test checkpoint == [1.0, 3.0]
    end
end

@testset "OverrideInit endpoint-only restart" begin
    function residual!(res, du, u, p, t)
        res[1] = du[1] + u[1]
        res[2] = u[2] - u[1]
        return nothing
    end
    initprob = SciMLBase.NonlinearProblem((u, p) -> u .- 1.0, [0.5, 0.5])
    initdata = SciMLBase.OverrideInitData(initprob, nothing, sol -> sol.u, nothing)
    f = SciMLBase.DAEFunction{true}(residual!; initialization_data = initdata)
    prob = DAEProblem(f, [-1.0, 0.0], [1.0, 1.0], (0.0, 0.5); differential_vars = [true, false])

    @testset "save_idxs = $save_idxs" for save_idxs in (nothing, [1], 1)
        integ = init(prob, IDA(); save_start = false, save_everystep = false, save_idxs)
        solve!(integ)
        endpoint = only(integ.sol.u)
        saved_endpoint = deepcopy(endpoint)
        reinit!(integ, [1.0, 1.0]; reinit_callbacks = false)
        @test isempty(integ.sol.u)
        @test isempty(integ.sol.t)
        @test endpoint == saved_endpoint
    end
end

@testset "Consistent IDA restart after stepping" begin
    function exact_state(t)
        x = 0.4 + 0.9 * exp(-1.7 * t) + 0.2 * sin(2.3 * t)
        return [x, x^2 + 0.25 * cos(2 * t)]
    end
    function residual!(res, du, u, p, t)
        x, z = u
        res[1] = du[1] + 1.7 * (x - 0.4 - 0.2 * sin(2.3 * t)) - 0.46 * cos(2.3 * t)
        res[2] = z - x^2 - 0.25 * cos(2 * t)
        return nothing
    end
    prob = DAEProblem(
        residual!, [-1.07, 0.0], exact_state(0.0), (0.0, 1.0);
        differential_vars = [true, false]
    )
    step_time, tf = 0.47, 1.35
    @testset "save_idxs = $save_idxs, t0 = $t0" for save_idxs in (nothing, [2, 1], 2), t0 in (step_time, last(prob.tspan))
        integ = init(
            prob, IDA(); initializealg = BrownFullBasicInit(), save_idxs,
            dense = false, save_start = true, abstol = 1.0e-11, reltol = 1.0e-9
        )
        step!(integ, step_time, true)
        @test integ.t == step_time
        guess = t0 == step_time ? copy(integ.u) : exact_state(t0)
        guess[2] += 0.75
        reinit!(integ, guess; t0, tf, reinit_callbacks = false)
        @test integ.t == t0
        @test only(integ.sol.t) == t0
        @test abs(integ.u[2] - integ.u[1]^2 - 0.25 * cos(2 * t0)) <= 2.0e-6
        @test isapprox(integ.u, exact_state(t0); atol = 2.0e-6, rtol = 0)
        expected = save_idxs === nothing ? exact_state(t0) : exact_state(t0)[save_idxs]
        @test isapprox(only(integ.sol.u), expected; atol = 2.0e-6, rtol = 0)
        sol = solve!(integ)
        @test sol.retcode == ReturnCode.Success
        @test last(sol.t) == tf
        @test isapprox(integ.u, exact_state(tf); atol = 2.0e-6, rtol = 0)
    end
end

@testset "IDA restart callback recovery" begin
    function residual!(r, du, u, active, t)
        r[1] = du[1] + u[1]
        r[2] = active[] ? u[2] - 1 : 1
        return nothing
    end

    @testset "$repair, stepped=$stepped, save_start=$save_start, initialize_save=$initialize_save" for stepped in (false, true),
            (repair, save_start, initialize_save) in (
                (:consistent, true, true), (:reproject, true, true),
                (:reproject, false, true), (:reproject, false, false),
                (:impossible, true, true), (:unmodified, true, true), (:disabled, true, true),
                (:success, true, true),
            )
        active, calls = Ref(true), Ref(0)
        saves_seen = Ref(0)
        function initialize_callback(c, u, t, integ)
            calls[] += 1
            if calls[] > 1
                saves_seen[] = length(integ.sol.u)
                if repair === :success
                    u[1] = 2.0
                elseif repair in (:consistent, :reproject, :disabled)
                    integ.p[] = true
                end
                get_du(integ)[1] = -u[1]
            end
            return derivative_discontinuity!(integ, calls[] > 1 && repair !== :unmodified)
        end
        callback = DiscreteCallback(
            (u, t, integ) -> false, identity;
            initialize = initialize_callback, save_positions = (false, true)
        )
        prob = DAEProblem(
            residual!, [-1.0, 0.0], [1.0, 1.0], (0.0, 1.0), active;
            differential_vars = [true, false]
        )
        integ = init(
            prob, IDA(); initializealg = BrownFullBasicInit(), callback, dense = false,
            save_start, save_everystep = false, abstol = 1.0e-10, reltol = 1.0e-8
        )
        stepped && step!(integ, 0.2, true)
        t0 = repair === :success ? 0.4 : 1.0
        tf = t0 + 0.75
        active[] = repair === :success
        z = repair === :reproject ? 2.0 : 1.0
        reinit!(integ, [1.0, z]; t0, tf, reinit_callbacks = repair !== :disabled, initialize_save)
        @test calls[] == (repair === :disabled ? 1 : 2)
        @test saves_seen[] == (repair === :success ? 1 : 0)

        if repair in (:impossible, :unmodified, :disabled)
            @test integ.sol.retcode == ReturnCode.InitialFailure
            @test isempty(integ.sol.t) && isempty(integ.sol.u)
            step!(integ)
            @test solve!(integ).retcode == ReturnCode.InitialFailure
            @test integ.t == t0 && isempty(integ.sol.t)
            active[] = true
            reinit!(integ, [1.0, 1.0]; t0, tf, reinit_callbacks = false)
            @test calls[] == (repair === :disabled ? 1 : 2)
        elseif repair === :success
            @test integ.sol.t == [t0, t0]
            @test integ.sol.u ≈ [[1.0, 1.0], [2.0, 1.0]]
        else
            saved = save_start || initialize_save
            @test integ.sol.t == (saved ? [t0] : Float64[])
            if saved
                @test only(integ.sol.u) ≈ [1.0, 1.0]
            else
                @test isempty(integ.sol.u)
            end
        end

        x0 = repair === :success ? 2.0 : 1.0
        @test integ.sol.retcode == ReturnCode.Default
        @test integ.u ≈ [x0, 1.0] atol = 1.0e-8
        @test get_du(integ)[1] ≈ -x0 atol = 1.0e-8
        sol = solve!(integ)
        @test sol.retcode == ReturnCode.Success
        @test last(sol.t) == tf
        @test last(sol.u) ≈ [x0 * exp(-(tf - t0)), 1.0] atol = 1.0e-7
    end
end

@testset "IDA restart uses current parameters" begin
    function residual!(r, du, u, p, t)
        r[1] = du[1] + p[1] * u[1]
        r[2] = u[2] - p[1]
        return nothing
    end
    @testset "replace=$replace" for replace in (false, true)
        prob = DAEProblem(
            residual!, [-1.0, 0.0], [1.0, 1.0], (0.0, 1.0), [1.0];
            differential_vars = [true, false]
        )
        integ = init(
            prob, IDA(); initializealg = BrownFullBasicInit(), dense = false,
            abstol = 1.0e-9, reltol = 1.0e-7
        )
        t0, tf = 0.4, 0.75
        step!(integ, t0, true)
        if replace
            integ.p = [1.1]
        else
            integ.p[1] = 1.1
        end
        reinit!(integ, [integ.u[1], 1.1]; t0, tf, reinit_callbacks = false)
        @test integ.u ≈ [exp(-t0), 1.1] atol = 2.0e-6
        @test get_du(integ)[1] ≈ -1.1 * exp(-t0) atol = 2.0e-6
        @test only(integ.sol.u) == integ.u
        sol = solve!(integ)
        @test sol.retcode == ReturnCode.Success
        @test last(sol.t) == tf
        @test last(sol.u) ≈ [exp(-t0 - 1.1 * (tf - t0)), 1.1] atol = 2.0e-6
    end
end

@testset "Caller repair of failed Brown initialization" begin
    function residual!(r, du, u, active, t)
        r[1] = du[1] + u[1]
        r[2] = active[] ? u[2] - 1 : 1
        return nothing
    end

    @testset "$mode, step=$by_step, reverse=$reverse" for by_step in (false, true),
            (mode, reverse) in ((:fresh, false), (:unstepped, false), (:stepped, false), (:stepped, true))
        active = Ref(mode !== :fresh)
        t0 = mode === :fresh ? 0.0 : 1.0
        tf = t0 + (reverse ? -0.35 : 0.35)
        prob = DAEProblem(
            residual!, [-1.0, 0.0], [1.0, active[] ? 1.0 : 2.0],
            mode === :fresh ? (t0, tf) : (0.0, 1.0), active;
            differential_vars = [true, false]
        )
        integ = init(
            prob, IDA(); initializealg = BrownFullBasicInit(), dense = false,
            abstol = 1.0e-10, reltol = 1.0e-8, advance_to_tstop = by_step
        )
        if mode !== :fresh
            mode === :stepped && step!(integ, 0.2, true)
            active[] = false
            reinit!(
                integ, [1.0, 2.0]; t0, tf, reinit_callbacks = false,
                tstops = ((t0 + tf) / 2,)
            )
        end
        @test check_error!(integ) == ReturnCode.InitialFailure
        @test isempty(integ.sol.t) && isempty(integ.sol.u)
        integ(t0)
        @test check_error!(integ) == ReturnCode.InitialFailure
        integ(similar(integ.u), t0)
        @test check_error!(integ) == ReturnCode.InitialFailure
        step!(integ)
        @test integ.t == t0
        @test integ.sol.retcode == ReturnCode.InitialFailure

        active[] = true
        derivative_discontinuity!(integ, true)
        if by_step
            step!(integ, tf - t0, true)
        else
            solve!(integ)
        end
        @test successful_retcode(integ.sol)
        @test integ.t == tf
        @test integ.u ≈ [exp(t0 - tf), 1.0] atol = 2.0e-6
        @test first(integ.sol.t) == t0
        @test first(integ.sol.u) ≈ [1.0, 1.0] atol = 1.0e-8
    end
end

@testset "Finalization after failed Brown restart" begin
    function residual!(r, du, u, active, t)
        r[1] = du[1] + u[1]
        r[2] = active[] ? u[2] - 1 : 1
        return nothing
    end

    @testset "$start, reinit_callbacks=$enabled, early_free=$early_free" for (start, enabled, early_free) in (
            (:solved, true, false), (:solved, false, false),
            (:unstepped, true, false), (:unstepped, false, true),
            (:solved, true, true), (:fresh_failure, true, false),
        )
        initialized, finalized = Ref(0), Float64[]
        function initialize_callback(c, u, t, integ)
            initialized[] += 1
            return derivative_discontinuity!(integ, false)
        end
        function finalize_callback(c, u, t, integ)
            push!(finalized, t)
            if integ.sol.retcode == ReturnCode.InitialFailure
                savevalues!(integ, true)
            end
            return nothing
        end
        callback = DiscreteCallback(
            (u, t, integ) -> false, identity;
            initialize = initialize_callback, finalize = finalize_callback
        )
        active = Ref(start !== :fresh_failure)
        prob = DAEProblem(
            residual!, [-1.0, 0.0], [1.0, 1.0], (0.0, 1.0), active;
            differential_vars = [true, false]
        )
        if start === :fresh_failure
            sol = solve(prob, IDA(); callback, initializealg = BrownFullBasicInit(), dense = false)
            @test sol.retcode == ReturnCode.InitialFailure
            @test initialized[] == 1
            @test finalized == [0.0]
            @test isempty(sol.t) && isempty(sol.u)
            continue
        end

        integ = init(prob, IDA(); callback, initializealg = BrownFullBasicInit(), dense = false)
        before = Float64[]
        if start === :solved
            @test successful_retcode(solve!(integ))
            push!(before, 1.0)
        end
        active[] = false
        reinit!(integ, [1.0, 2.0]; t0 = 0.4, tf = 0.75, reinit_callbacks = enabled)
        @test initialized[] == (enabled ? 2 : 1)
        @test finalized == before
        expected = start === :solved && !enabled ? before : [before; 0.4]
        derivative_discontinuity!(integ, true)
        sol = solve!(integ; early_free)
        @test sol.retcode == ReturnCode.InitialFailure
        @test integ.t == 0.4
        @test isempty(sol.t) && isempty(sol.u)
        @test !integ.derivative_discontinuity
        @test isempty(integ.mem) == early_free
        @test initialized[] == (enabled ? 2 : 1)
        @test finalized == expected
        @test solve!(integ).retcode == ReturnCode.InitialFailure
        @test initialized[] == (enabled ? 2 : 1)
        @test finalized == expected
        @test isempty(integ.sol.u)
    end
end

@testset "Brown restart keeps callback resources until solve! ends" begin
    function residual!(r, du, u, active, t)
        r[1] = du[1] + u[1]
        r[2] = active[] ? u[2] - 1 : 1
        return nothing
    end
    @testset "$start, $restart, reinit_callbacks=$enabled" for start in (:unstepped, :stepped, :solved),
            (restart, enabled) in ((:consistent, false), (:consistent, true), (:repair, true), (:failure, false), (:failure, true))
        mktempdir() do dir
            path = joinpath(dir, "lifecycle")
            stream = Ref{IOStream}()
            initialized, finalized = Float64[], Float64[]
            function initialize_callback(c, u, t, integ)
                push!(initialized, t)
                if !isassigned(stream)
                    stream[] = open(path, "a")
                else
                    @test isopen(stream[])
                    restart === :repair && (integ.p[] = true)
                    get_du(integ)[1] = -u[1]
                end
                println(stream[], "init ", t)
                flush(stream[])
                return derivative_discontinuity!(integ, length(initialized) == 2)
            end
            function finalize_callback(c, u, t, integ)
                push!(finalized, t)
                println(stream[], "end ", t)
                flush(stream[])
                close(stream[])
                return nothing
            end
            callback = DiscreteCallback(
                (u, t, integ) -> false, identity;
                initialize = initialize_callback, finalize = finalize_callback
            )
            t0, tf = 0.4, 0.75
            initial_time = start === :unstepped && !enabled ? t0 : 0.0
            original_end = start === :solved ? t0 : 1.0
            x0 = start === :unstepped ? 1.0 : exp(t0)
            active = Ref(true)
            prob = DAEProblem(
                residual!, [-x0, 0.0], [x0, 1.0], (initial_time, original_end), active;
                differential_vars = [true, false]
            )
            integ = init(
                prob, IDA(); callback, initializealg = BrownFullBasicInit(), dense = false,
                abstol = 1.0e-10, reltol = 1.0e-8
            )
            try
                @test initialized == [initial_time]
                @test isempty(finalized)
                records = ["init $initial_time"]
                before = Float64[]
                have_resource = start !== :solved || enabled || restart !== :failure
                if start === :solved
                    @test successful_retcode(solve!(integ))
                    @test !isopen(stream[])
                    push!(before, t0)
                    push!(records, "end $t0")
                    have_resource && (stream[] = open(path, "a"))
                elseif start === :stepped
                    step!(integ, t0, true)
                    @test integ.t == t0
                end
                @test finalized == before
                @test readlines(path) == records
                @test isopen(stream[]) == have_resource

                active[] = restart === :consistent
                reinit!(integ, [1.0, 1.0]; t0, tf, reinit_callbacks = enabled)
                expected_initializations = enabled ? [initial_time, t0] : [initial_time]
                enabled && push!(records, "init $t0")
                @test initialized == expected_initializations
                @test finalized == before
                @test readlines(path) == records
                @test isopen(stream[]) == have_resource

                sol = solve!(integ)
                if restart === :failure
                    @test sol.retcode == ReturnCode.InitialFailure
                    @test integ.t == t0
                    @test isempty(sol.t) && isempty(sol.u)
                else
                    @test sol.retcode == ReturnCode.Success
                    @test integ.t == tf
                    @test integ.u ≈ [exp(t0 - tf), 1.0] atol = 2.0e-6
                end
                final_time = restart === :failure ? t0 : tf
                if have_resource
                    push!(before, final_time)
                    push!(records, "end $final_time")
                end
                @test finalized == before
                @test (readlines(path), isopen(stream[])) == (records, false)
                if restart === :failure
                    @test solve!(integ).retcode == ReturnCode.InitialFailure
                    @test finalized == before
                    @test readlines(path) == records
                end
            finally
                isassigned(stream) && isopen(stream[]) && close(stream[])
            end
        end
    end
end
