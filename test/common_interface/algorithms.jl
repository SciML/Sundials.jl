using SciMLBase: SciMLBase, alg_order
using Sundials
using Test

# These private test types exercise the generic contract without depending on
# any concrete Sundials solver implementation.
struct TestODEAlgorithm <: Sundials.SundialsODEAlgorithm{:TestMethod, :TestLinearSolver}
    max_order::Int
end

struct TestDAEAlgorithm <: Sundials.SundialsDAEAlgorithm{:TestLinearSolver}
    max_order::Int
end

@testset "Sundials algorithm interface" begin
    ode_alg = TestODEAlgorithm(7)
    dae_alg = TestDAEAlgorithm(3)

    @test alg_order(ode_alg) == 7
    @test alg_order(dae_alg) == 3
    @test Sundials.method_choice(ode_alg) === :TestMethod
    @test Sundials.method_choice(dae_alg) === :Newton
    @test Sundials.linear_solver(ode_alg) === :TestLinearSolver
    @test Sundials.linear_solver(dae_alg) === :TestLinearSolver
end

if isdefined(SciMLBase, :alg_spec) && isdefined(SciMLBase, :ODEAlgSpec) && isdefined(SciMLBase, :NonlinearAlgSpec)
    @testset "SciMLBase.alg_spec metadata" begin
        adams = SciMLBase.alg_spec(CVODE_Adams)
        @test adams isa SciMLBase.ODEAlgSpec
        @test adams.id === :cvode_adams
        @test adams.provider === :sundials
        @test adams.dense === true
        @test adams.mass_matrix === false
        @test SciMLBase.alg_spec(CVODE_Adams()) === adams

        bdf = SciMLBase.alg_spec(CVODE_BDF)
        @test bdf isa SciMLBase.ODEAlgSpec
        @test bdf.id === :cvode_bdf
        @test bdf.provider === :sundials
        @test :stiff in bdf.domains
        @test bdf.mass_matrix === false
        @test SciMLBase.alg_spec(CVODE_BDF()) === bdf

        ark_specs = SciMLBase.alg_spec(ARKODE)
        @test ark_specs isa Tuple
        @test length(ark_specs) == 2
        @test all(s -> s isa SciMLBase.ODEAlgSpec, ark_specs)
        @test Set(s.id for s in ark_specs) == Set((:arkode_dp5, :arkode_order6))
        @test all(s -> s.provider === :sundials && s.mass_matrix === false, ark_specs)
        @test all(s -> s.constructor() isa ARKODE, ark_specs)
        @test SciMLBase.alg_spec(ARKODE(Sundials.Explicit())) === ark_specs

        kinsol_specs = SciMLBase.alg_spec(KINSOL)
        @test kinsol_specs isa Tuple
        @test length(kinsol_specs) == 2
        @test all(s -> s isa SciMLBase.NonlinearAlgSpec, kinsol_specs)
        @test Set(s.id for s in kinsol_specs) == Set((:kinsol_dense, :kinsol_gmres))
        @test all(s -> s.provider === :sundials && s.static === false, kinsol_specs)
        @test any(s -> s.id === :kinsol_gmres && s.krylov === true, kinsol_specs)
        @test all(s -> s.constructor() isa KINSOL, kinsol_specs)
    end
end
